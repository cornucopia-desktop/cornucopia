// Steps that run off the frame, each on a thread of its own that wakes a tick when it ends:
// shell steps, and pearuser's file operations.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "../../libsc2ui/src"
import "listing"

Shell_Work :: distinct string  // sh -c this, the value on stdin

File_Operation :: enum {
    Copy,
    Move,
    Trash,
}

FILE_OPERATION_NAMES := [File_Operation]string {
    .Copy  = "copy",
    .Move  = "move",
    .Trash = "trash",
}

// The value's paths, one a line. copy and move take one folder; trash takes none.
File_Work :: struct {
    operation: File_Operation,
    arguments: []string,
}

Work :: union #no_nil {
    Shell_Work,
    File_Work,
}

// Until done is set, only its thread touches what is past folder.
Step_Run :: struct {
    work:           Work,
    text:           string,  // the step as written, for problems
    input, folder:  string,  // folder: where it runs, the workspace
    output, errors: []u8,
    exit_code:      int,
    problem:        os.Error,  // from starting it
    done:           bool,
}

// Takes ownership of work's text.
step_run_start :: proc(run: ^Step_Run) {
    thread.create_and_start_with_poly_data(run, proc(run: ^Step_Run) {
        defer {
            sync.atomic_store(&run.done, true)
            ui.wake()
        }
        switch work in run.work {
        case Shell_Work:
            shell_run(run, string(work))
        case File_Work:
            file_run(run, work)
        }
    }, self_cleanup = true)
}

step_run_done :: proc(run: ^Step_Run) -> bool {
    return sync.atomic_load(&run.done)
}

step_run_free :: proc(run: ^Step_Run) {
    switch work in run.work {
    case Shell_Work:
        delete(string(work))
    case File_Work:
        for argument in work.arguments {
            delete(argument)
        }
        delete(work.arguments)
    }
    delete(run.text)
    delete(run.input)
    delete(run.folder)
    delete(run.output)
    delete(run.errors)
    free(run)
}

@(private = "file")
shell_run :: proc(run: ^Step_Run, command: string) {
    stdin_read, stdin_write := os.pipe() or_else panic("pearuser: no pipe")
    stdout_read, stdout_write := os.pipe() or_else panic("pearuser: no pipe")
    stderr_read, stderr_write := os.pipe() or_else panic("pearuser: no pipe")
    defer os.close(stdout_read)
    defer os.close(stderr_read)
    process: os.Process
    process, run.problem = os.process_start({command = {"sh", "-c", command}, working_dir = run.folder, stdin = stdin_read, stdout = stdout_write, stderr = stderr_write})
    os.close(stdin_read)
    os.close(stdout_write)
    os.close(stderr_write)
    if run.problem != nil {
        os.close(stdin_write)
        return
    }
    // stdin and stderr each on a thread of their own, so a full pipe never stalls the others
    writer := thread.create_and_start_with_poly_data2(stdin_write, run.input, proc(stdin_write: ^os.File, input: string) {
        os.write_string(stdin_write, input)
        os.close(stdin_write)
    })
    reader := thread.create_and_start_with_poly_data2(stderr_read, &run.errors, proc(stderr_read: ^os.File, errors: ^[]u8) {
        errors^, _ = os.read_entire_file_from_file(stderr_read, context.allocator)
    })
    run.output, _ = os.read_entire_file_from_file(stdout_read, context.allocator)
    thread.join_multiple(writer, reader)
    thread.destroy(writer)
    thread.destroy(reader)
    state, _ := os.process_wait(process)
    run.exit_code = state.exit_code
}

// Its new paths are the output; a problem is the errors, and exit 1.
@(private = "file")
file_run :: proc(run: ^Step_Run, work: File_Work) {
    paths := strings.split_lines(strings.trim_space(run.input), context.temp_allocator)
    placed, problem: string
    ok: bool
    switch {
    case strings.trim_space(run.input) == "":
        problem = fmt.tprintf("%s takes paths, one a line", FILE_OPERATION_NAMES[work.operation])
    case work.operation == .Trash && len(work.arguments) == 0:
        placed, problem, ok = listing.trash(paths)
    case work.operation != .Trash && len(work.arguments) == 1:
        folder := folder_resolve(work.arguments[0], run.folder)
        if !os.is_dir(folder) {
            problem = fmt.tprintf("not a folder: %s", folder)
        } else if work.operation == .Copy {
            placed, problem, ok = listing.copy(paths, folder)
        } else {
            placed, problem, ok = listing.move(paths, folder)
        }
    case work.operation == .Trash:
        problem = "trash takes no words"
    case:
        problem = fmt.tprintf("%s takes one folder", FILE_OPERATION_NAMES[work.operation])
    }
    run.output = transmute([]u8)strings.clone(placed)
    run.errors = transmute([]u8)strings.clone(problem)
    run.exit_code = ok ? 0 : 1
}

// ~ is home; a relative one is under the workspace. Temp-allocated.
@(private = "file")
folder_resolve :: proc(argument, workspace: string) -> string {
    expanded := home_expand(argument)
    if filepath.is_abs(expanded) {
        return expanded
    }
    return filepath.join({workspace, expanded}, context.temp_allocator) or_else expanded
}
