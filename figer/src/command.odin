// Running a system's commands and reading their output (ws.md decision 4). A failure is said in
// the CL.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import ui "libs:libsc2ui/src"

// A command run off the frame loop, for one that can block. Its end runs a tick, and the home
// takes it with job_end.
Job :: struct {
    command:      []string,
    work:         proc(job: ^Job),  // run in place of a command, with command as its arguments; it sets output
    input:        [len(ui.Secret{}.buffer) + 1]u8,  // written to its stdin, then zeroed
    input_length: int,
    state:        os.Process_State,
    output:       []byte,
    errors:       []byte,
    error:        os.Error,
    ended:        bool,  // set last, by the job's thread
}

// A command that runs while its home shows and prints on each change of its system, as `pactl
// subscribe` and `dbus-monitor` do. Its output runs a tick and marks it changed.
Watch :: struct {
    ignored: string,  // a line with this is no change
    changed: bool,    // set by the reader's thread
}

// One run of a watch's command, freed by its own thread: a new run can start before this one's ends.
@(private = "file")
Watch_Reader :: struct {
    watch:  ^Watch,
    output: ^os.File,
}

@(private = "file")
Folder :: struct {
    events: linux.Fd,
    folder: linux.Wd,
}

// What watches for the home shown: commands, and folders under inotify.
@(private = "file")
watching: [dynamic]union {
    os.Process,
    Folder,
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

// A job not started yet, for job_begin.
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

// Ends a job that never started, as failed with reason.
job_refuse :: proc(job: ^Job, reason: string) {
    job.errors = transmute([]byte)strings.clone(reason, runtime.heap_allocator())
    sync.atomic_store(&job.ended, true)
}

@(private = "file")
job_run :: proc(job: ^Job) {
    defer free_all(context.temp_allocator)
    switch {
    case job.work != nil:
        job.work(job)
        job.state.success = true
    case job.input_length > 0:
        job_run_with_input(job)
    case:
        job.state, job.output, job.errors, job.error = os.process_exec({command = job.command}, runtime.heap_allocator())
    }
    sync.atomic_store(&job.ended, true)
    ui.wake()
}

// The input fits a pipe's buffer, so it is written before the command starts.
@(private = "file")
job_run_with_input :: proc(job: ^Job) {
    defer mem.zero_explicit(&job.input, len(job.input))
    reader, writer, error := os.pipe()
    if error != nil {
        job.error = error
        return
    }
    defer os.close(reader)
    _, job.error = os.write(writer, job.input[:job.input_length])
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

// Starts command; called from a watched home's start.
watch_start :: proc(figer: ^Figer, watch: ^Watch, command: ..string) {
    output, writer, error := os.pipe()
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        return
    }
    process: os.Process
    process, error = os.process_start({command = command, stdout = writer})
    os.close(writer)
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        os.close(output)
        return
    }
    append(&watching, process)
    sync.atomic_store(&watch.changed, false)
    reader := new(Watch_Reader, runtime.heap_allocator())
    reader^ = {watch, output}
    ui.reader_start(reader, watch_wait)
}

// Watches folder; called from a watched home's start. Its changes are ui.watch_take's.
watch_folder_start :: proc(watch: ^ui.Watch, folder: string) {
    if watch.events == 0 {
        ui.watch_open(watch)
    }
    path := strings.clone_to_cstring(folder, context.temp_allocator)
    added, error := linux.inotify_add_watch(watch.events, path, {.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE})
    if error == .NONE {
        append(&watching, Folder{watch.events, added})
        ui.watch_take(watch)
    }
}

// Ends what watches for the home shown: each command is killed and reaped, and its reader then
// reads the end and stops.
watches_stop :: proc() {
    for source in watching {
        switch source in source {
        case os.Process:
            _ = os.process_kill(source)  // one that already ended is still reaped
            _, _ = os.process_wait(source)
        case Folder:
            linux.inotify_rm_watch(source.events, source.folder)
        }
    }
    clear(&watching)
}

// A change not taken yet has run its tick, so more output runs none.
@(private = "file")
watch_wait :: proc(reader: ^Watch_Reader) -> bool {
    buffer: [4096]byte
    for {
        count, error := os.read(reader.output, buffer[:])
        if count <= 0 || error != nil {
            os.close(reader.output)
            free(reader, runtime.heap_allocator())
            return false
        }
        if watch_has_change(reader.watch, string(buffer[:count])) && !sync.atomic_exchange(&reader.watch.changed, true) {
            return true
        }
    }
}

@(private = "file")
watch_has_change :: proc(watch: ^Watch, output: string) -> bool {
    text := output
    for line in strings.split_lines_iterator(&text) {
        if line != "" && (watch.ignored == "" || !strings.contains(line, watch.ignored)) {
            return true
        }
    }
    return false
}

// True once after each change.
watch_changed :: proc(watch: ^Watch) -> bool {
    return sync.atomic_exchange(&watch.changed, false)
}
