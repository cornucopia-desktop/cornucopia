// Runs off the frame, each on a thread of its own that wakes a tick when it ends. The host runs
// bash and programs; an app keeps its own kinds of work in a pool of its own, on Run.
package host

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"

Shell_Work :: distinct string  // bash -c this, the input on stdin
Program_Work :: distinct []string  // a program and its arguments, no shell

Work :: union #no_nil {
    Shell_Work,
    Program_Work,
}

RUN_TEXT_CAPACITY :: 4096

// What ran and what it gave. Until done is set, only its thread touches what is past folder.
Run :: struct {
    text:           [RUN_TEXT_CAPACITY]u8,  // what runs, for problems; a longer one is cut
    text_length:    int,
    input:          string,
    folder:         ui.Path,  // where it runs, the folder hook's
    output, errors: []u8,
    exit_code:      int,
    problem:        os.Error,  // from starting it
    done:           bool,
}

// How a run's end is given back to its line.
Giving :: enum {
    Piece,  // the output and the exit status
    Words,  // the words bash printed, one per \0
    Output,  // the output; a nonzero exit is an error with its stderr
    Test,  // true on exit 0
    Paths,  // the output's lines; a failure is an error
}

// A line waiting on a run off the frame.
Waiting :: struct {
    line:   ^lua.State,
    run:    Run,
    giving: Giving,
}

// run is a zeroed slot, held until done.
run_set :: proc(run: ^Run, text, input, folder: string) {
    run.text_length = copy(run.text[:], text)
    run.input = strings.clone(input)
    ui.path_set(&run.folder, folder)
}

// Starts work on run, a zeroed slot held until done. Takes work: its thread frees it.
run_start :: proc(run: ^Run, work: Work, text, input, folder: string) {
    run_set(run, text, input, folder)
    thread.create_and_start_with_poly_data2(run, work, proc(run: ^Run, work: Work) {
        defer run_end(run)
        work := work
        defer work_free(&work)
        switch command in work {
        case Shell_Work:
            program_run(run, {"bash", "-c", string(command)})
        case Program_Work:
            program_run(run, ([]string)(command))
        }
    }, self_cleanup = true)
}

// Called last on the run's thread.
run_end :: proc(run: ^Run) {
    sync.atomic_store(&run.done, true)
    ui.wake()
}

run_done :: proc(run: ^Run) -> bool {
    return sync.atomic_load(&run.done)
}

run_text :: proc(run: ^Run) -> string {
    return string(run.text[:run.text_length])
}

// What it holds; the slot stays.
run_free :: proc(run: ^Run) {
    delete(run.input)
    delete(run.output)
    delete(run.errors)
}

// Starts work and waits the line until it ends. Takes work.
run_wait :: proc(host: ^Host, line: ^lua.State, giving: Giving, text, input: string, work: Work) -> c.int {
    waiting, taken := slot_take(&host.waiting)
    if !taken {
        work := work
        work_free(&work)
        return fail(line, fmt.tprintf("%d runs are waiting already", JOBS_MAX))
    }
    waiting.line, waiting.giving = line, giving
    run_start(&waiting.run, work, text, input, host.hooks.folder(host))
    return line_wait(line)
}

// Lines whose run has ended go on.
runs_take :: proc(host: ^Host) {
    for waiting in slots_used(&host.waiting) {
        if !run_done(&waiting.run) {
            continue
        }
        host.disk_checked = {}  // it may have written the shown text's file
        host.hooks.run_ended(host)
        run_give(host, waiting.line, waiting.giving, &waiting.run)
        run_free(&waiting.run)
        slot_give(&host.waiting, waiting)
    }
}

// The run's end goes back to line, as giving says.
run_give :: proc(host: ^Host, line: ^lua.State, giving: Giving, run: ^Run) {
    if run.problem != nil {
        line_fail(host, line, fmt.tprintf("%s does not start: %s", run_text(run), os.error_string(run.problem)))
        return
    }
    output := strings.clone(string(run.output), context.temp_allocator)
    errors := strings.trim_space(string(run.errors))
    failure := errors != "" ? strings.clone(errors, context.temp_allocator) : fmt.tprintf("%s exited %d", run_text(run), run.exit_code)
    switch giving {
    case .Piece:
        if errors != "" {
            host.hooks.output(host, line, failure)
        }
        line_give(host, line, output, run.exit_code)
    case .Test:
        line_give(host, line, run.exit_code == 0)
    case .Words, .Output, .Paths:
        if run.exit_code != 0 {
            line_fail(host, line, failure)
            return
        }
        #partial switch giving {
        case .Words:
            words := strings.split(output, "\x00", context.temp_allocator)
            line_give(host, line, words[:len(words) - 1])  // the last is after the last \0
        case .Output:
            line_give(host, line, output)
        case .Paths:
            line_give(host, line, lines_of(strings.trim_space(output)))
        }
    }
}

// libpearline's piece_run(text, input): bash -c text in the folder hook's; gives the output and
// the exit status.
@(private)
piece_run :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text := lua_string(state, 1)
    return run_wait(host_of(state), state, .Piece, text, lua_string(state, 2), Shell_Work(strings.clone(text)))
}

// libpearline's words_expand(text): the words bash makes of text.
@(private)
words_expand :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text := lua_string(state, 1)
    script := fmt.tprintf("set -- %s && for word do printf '%%s\\0' \"$word\"; done", text)
    return run_wait(host_of(state), state, .Words, text, "", Shell_Work(strings.clone(script)))
}

// Its lines; none from empty text. Temp-allocated.
@(private = "file")
lines_of :: proc(text: string) -> []string {
    if text == "" {
        return {}
    }
    return strings.split_lines(text, context.temp_allocator)
}

@(private = "file")
work_free :: proc(held: ^Work) {
    switch work in held^ {
    case Shell_Work:
        delete(string(work))
    case Program_Work:
        for word in work {
            delete(word)
        }
        delete(([]string)(work))
    }
}

// (hole pearline-stream-and-cancel :tags (pome pearuser) :sev gap) program_run reads stdout and stderr to EOF before reporting any output and has no way to cancel a running job, so slow builds show nothing until exit and a hung run stays stuck.
@(private = "file")
program_run :: proc(run: ^Run, command: []string) {
    Pipe :: struct {
        read, write: ^os.File,
    }
    pipes: [3]Pipe  // stdin, stdout, stderr
    for &pipe, index in pipes {
        pipe.read, pipe.write, run.problem = os.pipe()
        if run.problem != nil {
            for opened in pipes[:index] {
                os.close(opened.read)
                os.close(opened.write)
            }
            return
        }
    }
    stdin_read, stdin_write := pipes[0].read, pipes[0].write
    stdout_read, stdout_write := pipes[1].read, pipes[1].write
    stderr_read, stderr_write := pipes[2].read, pipes[2].write
    defer os.close(stdout_read)
    defer os.close(stderr_read)
    process: os.Process
    process, run.problem = os.process_start({command = command, working_dir = ui.path_string(&run.folder), stdin = stdin_read, stdout = stdout_write, stderr = stderr_write})
    os.close(stdin_read)
    os.close(stdout_write)
    os.close(stderr_write)
    if run.problem != nil {
        os.close(stdin_write)
        return
    }
    // stdin and stderr each on a thread of their own, so a full pipe never stalls the others
    writer: ^thread.Thread
    if run.input == "" {
        os.close(stdin_write)
    } else {
        writer = thread.create_and_start_with_poly_data2(stdin_write, run.input, proc(stdin_write: ^os.File, input: string) {
            os.write_string(stdin_write, input)
            os.close(stdin_write)
        })
    }
    reader := thread.create_and_start_with_poly_data2(stderr_read, &run.errors, proc(stderr_read: ^os.File, errors: ^[]u8) {
        errors^, _ = os.read_entire_file_from_file(stderr_read, context.allocator)
    })
    run.output, _ = os.read_entire_file_from_file(stdout_read, context.allocator)
    if writer != nil {
        thread.destroy(writer)  // joins it
    }
    thread.destroy(reader)
    state, _ := os.process_wait(process)
    run.exit_code = state.exit_code
}
