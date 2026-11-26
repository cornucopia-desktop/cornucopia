// Running a system's commands and reading their output (ws.md decision 4). A failure is said in
// the CL.
package figer

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "../../libsc2ui/src"

// A command run off the frame loop, for one that can block. Its end runs a tick, and the home
// takes it with job_end.
Job :: struct {
    command: []string,
    input:   Maybe([]byte),  // written to its stdin, then zeroed
    state:   os.Process_State,
    output:  []byte,
    errors:  []byte,
    error:   os.Error,
    ended:   bool,  // set last, by the job's thread
}

// A command that runs while figer does and prints on each change of its system, as `pactl
// subscribe` and `dbus-monitor` do. Its output runs a tick and marks it changed.
Watch :: struct {
    started: bool,
    output:  ^os.File,
    changed: bool,  // set by the watch's thread
}

// Runs command and gives its stdout.
command_run :: proc(figer: ^Figer, command: ..string) -> (output: []byte, ran: bool) {
    state, stdout, stderr, error := os.process_exec({command = command}, context.temp_allocator)
    return stdout, command_succeeded(figer, command, state, stdout, stderr, error)
}

// Runs command and reads its JSON into into.
command_read_json :: proc(figer: ^Figer, into: ^$T, allocator: runtime.Allocator, command: ..string) -> bool {
    output, ran := command_run(figer, ..command)
    if !ran {
        return false
    }
    if error := json.unmarshal(output, into, allocator = allocator); error != nil {
        say(figer, fmt.tprint(strings.join(command, " ", context.temp_allocator), "gave no JSON:", error))
        return false
    }
    return true
}

// Says why a command failed: its last line on stderr, else on stdout, where bluetoothctl puts
// its errors.
@(private = "file")
command_succeeded :: proc(figer: ^Figer, command: []string, state: os.Process_State, output, errors: []byte, error: os.Error) -> bool {
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        return false
    }
    if state.success {
        return true
    }
    for text in ([?][]byte{errors, output}) {
        if line := last_line(text); line != "" {
            say(figer, strings.concatenate({command[0], ": ", line}, context.temp_allocator))
            return false
        }
    }
    say(figer, fmt.tprint(strings.join(command, " ", context.temp_allocator), "failed"))
    return false
}

@(private = "file")
last_line :: proc(text: []byte) -> string {
    lines := strings.split_lines(strings.trim_space(string(text)), context.temp_allocator)
    return strings.trim_space(lines[len(lines) - 1])
}

job_start :: proc(command: ..string) -> ^Job {
    job := job_new(..command)
    job_begin(job)
    return job
}

// A job not started yet, for job_begin or job_begin_with_input.
job_new :: proc(command: ..string) -> ^Job {
    allocator := runtime.heap_allocator()
    job := new(Job, allocator)
    job.command = make([]string, len(command), allocator)
    for word, index in command {
        job.command[index] = strings.clone(word, allocator)
    }
    return job
}

job_begin :: proc(job: ^Job) {
    thread.create_and_start_with_poly_data(job, job_run, self_cleanup = true)
}

job_begin_with_input :: proc(job: ^Job, input: []byte) {
    job.input = slice.clone(input, runtime.heap_allocator())
    job_begin(job)
}

// Ends a job that never started, as failed with reason.
job_refuse :: proc(job: ^Job, reason: string) {
    job.errors = transmute([]byte)strings.clone(reason, runtime.heap_allocator())
    sync.atomic_store(&job.ended, true)
}

@(private = "file")
job_run :: proc(job: ^Job) {
    if input, ok := job.input.?; ok {
        job_run_with_input(job, input)
    } else {
        job.state, job.output, job.errors, job.error = os.process_exec({command = job.command}, runtime.heap_allocator())
    }
    sync.atomic_store(&job.ended, true)
    ui.wake()
}

// The input fits a pipe's buffer, so it is written before the command starts.
@(private = "file")
job_run_with_input :: proc(job: ^Job, input: []byte) {
    defer {
        mem.zero_explicit(raw_data(input), len(input))
        delete(input, runtime.heap_allocator())
    }
    reader, writer, error := os.pipe()
    if error != nil {
        job.error = error
        return
    }
    defer os.close(reader)
    _, job.error = os.write(writer, input)
    os.close(writer)
    if job.error == nil {
        job.state, job.output, job.errors, job.error = os.process_exec({command = job.command, stdin = reader}, runtime.heap_allocator())
    }
}

job_ended :: proc(job: ^Job) -> bool {
    return sync.atomic_load(&job.ended)
}

// An ended job's stdout, until the frame's end, and frees the job.
job_end :: proc(figer: ^Figer, job: ^Job) -> (output: []byte, ran: bool) {
    ran = command_succeeded(figer, job.command, job.state, job.output, job.errors, job.error)
    output = slice.clone(job.output, context.temp_allocator)
    job_free(job)
    return
}

// job_end for a job whose failure is an answer, not an error: the CL says nothing.
job_end_quietly :: proc(job: ^Job) -> (output: []byte, ran: bool) {
    ran = job.error == nil && job.state.success
    output = slice.clone(job.output, context.temp_allocator)
    job_free(job)
    return
}

@(private = "file")
job_free :: proc(job: ^Job) {
    allocator := runtime.heap_allocator()
    for word in job.command {
        delete(word, allocator)
    }
    delete(job.command, allocator)
    delete(job.output, allocator)
    delete(job.errors, allocator)
    free(job, allocator)
}

// Starts command, once.
watch_start :: proc(figer: ^Figer, watch: ^Watch, command: ..string) {
    if watch.started {
        return
    }
    watch.started = true
    reader, writer, error := os.pipe()
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        return
    }
    _, error = os.process_start({command = command, stdout = writer})
    os.close(writer)
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        os.close(reader)
        return
    }
    watch.output = reader
    ui.reader_start(watch, watch_wait)
}

@(private = "file")
watch_wait :: proc(watch: ^Watch) -> bool {
    buffer: [4096]byte
    count, error := os.read(watch.output, buffer[:])
    if count <= 0 || error != nil {
        return false
    }
    sync.atomic_store(&watch.changed, true)
    return true
}

// True once after each change.
watch_changed :: proc(watch: ^Watch) -> bool {
    return sync.atomic_exchange(&watch.changed, false)
}

// `nmcli -t`'s fields: split on ':', where a field's own ':' and '\' come after a '\'.
colon_fields :: proc(line: string) -> []string {
    fields := make([dynamic]string, context.temp_allocator)
    field := strings.builder_make(context.temp_allocator)
    escaped := false
    for character in line {
        switch {
        case escaped:
            strings.write_rune(&field, character)
            escaped = false
        case character == '\\':
            escaped = true
        case character == ':':
            append(&fields, strings.clone(strings.to_string(field), context.temp_allocator))
            strings.builder_reset(&field)
        case:
            strings.write_rune(&field, character)
        }
    }
    append(&fields, strings.to_string(field))
    return fields[:]
}

// The value of the first "key: value" line with key, indented or not, as `upower -i` and
// `bluetoothctl info` print them.
field_value :: proc(output, key: string) -> (value: string, found: bool) {
    text := output
    for line in strings.split_lines_iterator(&text) {
        name, colon, rest := strings.partition(strings.trim_left_space(line), ":")
        if colon != "" && name == key {
            return strings.trim_space(rest), true
        }
    }
    return
}
