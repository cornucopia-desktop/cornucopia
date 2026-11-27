package pearuser

import "core:os"
import "core:sync"
import "core:thread"
import ui "../../libsc2ui/src"

// A shell step's child: sh -c in the workspace, the value on stdin. It runs on its own thread,
// which wakes a tick when the child ends; until done is set, only that thread touches the rest.
Shell_Run :: struct {
    command, input, folder: string,
    output, errors:         []u8,
    exit_code:              int,
    problem:                os.Error,  // from starting it
    done:                   bool,
}

shell_run_start :: proc(run: ^Shell_Run) {
    thread.create_and_start_with_poly_data(run, shell_run, self_cleanup = true)
}

shell_run_done :: proc(run: ^Shell_Run) -> bool {
    return sync.atomic_load(&run.done)
}

@(private = "file")
shell_run :: proc(run: ^Shell_Run) {
    defer {
        sync.atomic_store(&run.done, true)
        ui.wake()
    }
    stdin_read, stdin_write := os.pipe() or_else panic("pearuser: no pipe")
    stdout_read, stdout_write := os.pipe() or_else panic("pearuser: no pipe")
    stderr_read, stderr_write := os.pipe() or_else panic("pearuser: no pipe")
    defer os.close(stdout_read)
    defer os.close(stderr_read)
    process: os.Process
    process, run.problem = os.process_start({command = {"sh", "-c", run.command}, working_dir = run.folder, stdin = stdin_read, stdout = stdout_write, stderr = stderr_write})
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

shell_run_free :: proc(run: ^Shell_Run) {
    delete(run.command)
    delete(run.input)
    delete(run.folder)
    delete(run.output)
    delete(run.errors)
    free(run)
}
