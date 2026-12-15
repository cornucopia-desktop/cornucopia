// Work that runs off the frame, each on a thread of its own that wakes a tick when it ends: bash,
// programs, and pearuser's file operations.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "libs:libsc2ui/src"
import "archive"
import "hz"
import "operations"

Shell_Work :: distinct string  // bash -c this, the input on stdin
Program_Work :: distinct []string  // a program and its arguments, no shell

File_Operation :: enum {
    Copy,
    Move,
    Extract,
    Trash,
    Rename,
}

FILE_OPERATION_NAMES := [File_Operation]string {
    .Copy    = "copy",
    .Move    = "move",
    .Extract = "extract",
    .Trash   = "trash",
    .Rename  = "rename",
}

// Each takes the value's paths, one a line.
Copy_Work :: struct {
    folder:      ui.Path,
    passwords:   map[string]string,  // the held ones, by archive
    temp_folder: Maybe(ui.Path),  // pearuser's, where paths inside an archive are extracted first
}

// A copy into folder, with the passwords held now.
copy_work_make :: proc(pearuser: ^Pearuser, folder: string) -> Copy_Work {
    work := Copy_Work{folder = ui.path_of(folder), passwords = passwords_clone(pearuser)}
    if temp, made := &pearuser.temp_folder.?; made {
        work.temp_folder = temp.path
    }
    return work
}

Move_Work :: struct {
    folder: ui.Path,
}

// Archives whole, and paths inside them, into folder, made if it is not there.
Extract_Work :: struct {
    folder:    ui.Path,
    passwords: map[string]string,  // the held ones, by archive
}

Trash_Work :: struct {}

// Each path, one a line, takes the name beside it.
Rename_Work :: struct {
    names: []string,
}

// An archive a copy needs a password for.
Archive_Lock :: struct {
    archive: string,
    problem: hz.Error,
}

// (hole host-lines) Shell_Work and Program_Work share a union with pearuser's file operations; the host's Work holds the first two and a per-app proc for the rest.
Work :: union #no_nil {
    Shell_Work,
    Program_Work,
    Copy_Work,
    Move_Work,
    Extract_Work,
    Trash_Work,
    Rename_Work,
}

STEP_TEXT_CAPACITY :: 4096

// Until done is set, only its thread touches what is past folder.
Step_Run :: struct {
    work:           Work,
    text:           [STEP_TEXT_CAPACITY]u8,  // what runs, for problems; a longer one is cut
    text_length:    int,
    input:          string,
    folder:         ui.Path,  // where it runs, line_folder's
    output, errors: []u8,
    exit_code:      int,
    problem:        os.Error,  // from starting it
    archive_locked: Maybe(Archive_Lock),
    done:           bool,
}

// run is a zeroed slot, held until done. Takes work.
step_run_start :: proc(run: ^Step_Run, work: Work, text, input, folder: string) {
    run.work = work
    run.text_length = copy(run.text[:], text)
    run.input = strings.clone(input)
    ui.path_set(&run.folder, folder)
    thread.create_and_start_with_poly_data(run, proc(run: ^Step_Run) {
        defer {
            sync.atomic_store(&run.done, true)
            ui.wake()
        }
        switch work in run.work {
        case Shell_Work:
            program_run(run, {"bash", "-c", string(work)})
        case Program_Work:
            program_run(run, ([]string)(work))
        case Copy_Work, Move_Work, Extract_Work, Trash_Work, Rename_Work:
            file_run(run)
        }
    }, self_cleanup = true)
}

step_run_done :: proc(run: ^Step_Run) -> bool {
    return sync.atomic_load(&run.done)
}

step_run_text :: proc(run: ^Step_Run) -> string {
    return string(run.text[:run.text_length])
}

// What it holds; the slot stays.
step_run_free :: proc(run: ^Step_Run) {
    work_free(&run.work)
    if lock, locked := run.archive_locked.?; locked {
        delete(lock.archive)
    }
    delete(run.input)
    delete(run.output)
    delete(run.errors)
}

work_free :: proc(held: ^Work) {
    switch work in held^ {
    case Shell_Work:
        delete(string(work))
    case Program_Work:
        for word in work {
            delete(word)
        }
        delete(([]string)(work))
    case Copy_Work:
        passwords_delete(work.passwords)
    case Extract_Work:
        passwords_delete(work.passwords)
    case Move_Work, Trash_Work:
    case Rename_Work:
        for name in work.names {
            delete(name)
        }
        delete(work.names)
    }
}

@(private = "file")
program_run :: proc(run: ^Step_Run, command: []string) {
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
file_run :: proc(run: ^Step_Run) {
    placed, problem, ok := file_work_run(run)
    run.output = transmute([]u8)strings.clone(placed)
    run.errors = transmute([]u8)strings.clone(problem)
    run.exit_code = ok ? 0 : 1
}

@(private = "file")
file_work_run :: proc(run: ^Step_Run) -> (placed, problem: string, ok: bool) {
    if strings.trim_space(run.input) == "" {
        return "", fmt.tprintf("%s takes paths, one a line", step_run_text(run)), false
    }
    paths := strings.split_lines(strings.trim_space(run.input), context.temp_allocator)
    _, is_copy := run.work.(Copy_Work)
    _, is_extract := run.work.(Extract_Work)
    if !is_copy && !is_extract && slice.any_of_proc(paths, archive.path_inside) {
        return "", fmt.tprintf("%s takes no path inside an archive; copy it out", step_run_text(run)), false
    }
    #partial switch &work in run.work {
    case Copy_Work:
        return copy_run(run, paths, &work)
    case Extract_Work:
        extracted, failure, extracted_ok := archive.extract_into(paths, ui.path_string(&work.folder), work.passwords)
        if !extracted_ok {
            return "", extract_failure_read(run, failure), false
        }
        return strings.join(extracted, "\n", context.temp_allocator), "", true
    case Move_Work:
        return operations.move(paths, ui.path_string(&work.folder))
    case Trash_Work:
        return operations.trash(paths)
    case Rename_Work:
        return operations.rename(paths, work.names)
    }
    return
}

// Paths inside an archive are extracted under the temp folder first, removed once they are copied.
@(private = "file")
copy_run :: proc(run: ^Step_Run, paths: []string, work: ^Copy_Work) -> (placed, problem: string, ok: bool) {
    folder := ui.path_string(&work.folder)
    if !slice.any_of_proc(paths, archive.path_inside) {
        return operations.copy(paths, folder)
    }
    temp_folder, given := &work.temp_folder.?
    if !given {
        return "", "no temp folder to extract into", false
    }
    temp, made := os.make_directory_temp(ui.path_string(temp_folder), "copy-*", context.temp_allocator)
    if made != nil {
        return "", fmt.tprintf("cannot make a folder to extract into: %s", os.error_string(made)), false
    }
    defer os.remove_all(temp)
    extracted, failure, extracted_ok := archive.paths_extract(paths, temp, work.passwords)
    if !extracted_ok {
        return "", extract_failure_read(run, failure), false
    }
    return operations.copy(extracted, folder)
}

// The problem's text; an archive that wants a password is kept, for the popup to ask.
@(private = "file")
extract_failure_read :: proc(run: ^Step_Run, failure: archive.Extract_Failure) -> string {
    if password_wanted(failure.problem) {
        run.archive_locked = Archive_Lock{strings.clone(failure.archive), failure.problem}
    }
    return fmt.tprintf("cannot extract from %s: %s", filepath.base(failure.archive), failure.message)
}

@(private = "file")
passwords_delete :: proc(passwords: map[string]string) {
    for archive_path, password in passwords {
        delete(archive_path)
        ui.secret_copy_delete(password)
    }
    delete(passwords)
}

