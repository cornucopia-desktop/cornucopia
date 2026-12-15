// pearuser's file operations, each on a thread of its own that wakes a tick when it ends. Bash and
// programs are the host's runs.
package pearuser

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:thread"
import ui "libs:libsc2ui/src"
import "archive"
import "hz"
import "operations"
import lua "vendor:lua/5.4"
import "host"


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

File_Work :: union #no_nil {
    Copy_Work,
    Move_Work,
    Extract_Work,
    Trash_Work,
    Rename_Work,
}

// A line waiting on a file operation, which takes paths, one a line, and gives its new ones.
File_Waiting :: struct {
    line:           ^lua.State,
    run:            host.Run,
    work:           File_Work,
    archive_locked: Maybe(Archive_Lock),  // set by its thread
    asking:         bool,  // a password question holds it until the run starts again
}

// Starts it and waits the line until it ends. Takes work.
file_run_wait :: proc(pearuser: ^Pearuser, line: ^lua.State, name: string, paths: []string, work: File_Work) -> c.int {
    waiting, taken := host.slot_take(&pearuser.file_runs)
    if !taken {
        work := work
        file_work_free(&work)
        return host.fail(line, fmt.tprintf("%d file operations are waiting already", host.JOBS_MAX))
    }
    waiting.line, waiting.work = line, work
    file_run_start(waiting, name, strings.join(paths, "\n", context.temp_allocator), line_folder(pearuser))
    return host.line_wait(line)
}

// Lines whose file operation has ended go on; one that needs an archive's password asks for it,
// then runs again.
file_runs_take :: proc(pearuser: ^Pearuser) {
    for waiting in host.slots_used(&pearuser.file_runs) {
        if waiting.asking || !host.run_done(&waiting.run) {
            continue
        }
        listings_refresh(pearuser)
        if lock, locked := waiting.archive_locked.?; locked && !host.popup_up(pearuser) {
            waiting.asking = true
            password_ask(pearuser, lock.archive, lock.problem, Step_Retry{waiting})
            continue
        }
        host.run_give(pearuser, waiting.line, .Paths, &waiting.run)
        file_waiting_free(pearuser, waiting)
    }
}

// Runs its work again, the passwords held now in it.
file_waiting_restart :: proc(pearuser: ^Pearuser, waiting: ^File_Waiting) {
    #partial switch &each in waiting.work {
    case Copy_Work:
        passwords_delete(each.passwords)
        each = copy_work_make(pearuser, ui.path_string(&each.folder))
    case Extract_Work:
        passwords_delete(each.passwords)
        each.passwords = passwords_clone(pearuser)
    }
    old := waiting.run
    file_lock_free(waiting)
    waiting.run = {}
    file_run_start(waiting, host.run_text(&old), old.input, ui.path_string(&old.folder))
    host.run_free(&old)
    waiting.asking = false
}

file_waiting_free :: proc(pearuser: ^Pearuser, waiting: ^File_Waiting) {
    host.run_free(&waiting.run)
    file_work_free(&waiting.work)
    file_lock_free(waiting)
    host.slot_give(&pearuser.file_runs, waiting)
}

@(private = "file")
file_run_start :: proc(waiting: ^File_Waiting, text, input, folder: string) {
    host.run_set(&waiting.run, text, input, folder)
    thread.create_and_start_with_poly_data(waiting, proc(waiting: ^File_Waiting) {
        defer host.run_end(&waiting.run)
        file_run(waiting)
    }, self_cleanup = true)
}

@(private = "file")
file_lock_free :: proc(waiting: ^File_Waiting) {
    if lock, locked := waiting.archive_locked.?; locked {
        delete(lock.archive)
    }
    waiting.archive_locked = nil
}

@(private = "file")
file_work_free :: proc(held: ^File_Work) {
    switch work in held^ {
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

// Its new paths are the output; a problem is the errors, and exit 1.
@(private = "file")
file_run :: proc(waiting: ^File_Waiting) {
    run := &waiting.run
    placed, problem, ok := file_work_run(waiting)
    run.output = transmute([]u8)strings.clone(placed)
    run.errors = transmute([]u8)strings.clone(problem)
    run.exit_code = ok ? 0 : 1
}

@(private = "file")
file_work_run :: proc(waiting: ^File_Waiting) -> (placed, problem: string, ok: bool) {
    run := &waiting.run
    if strings.trim_space(run.input) == "" {
        return "", fmt.tprintf("%s takes paths, one a line", host.run_text(run)), false
    }
    paths := strings.split_lines(strings.trim_space(run.input), context.temp_allocator)
    _, is_copy := waiting.work.(Copy_Work)
    _, is_extract := waiting.work.(Extract_Work)
    if !is_copy && !is_extract && slice.any_of_proc(paths, archive.path_inside) {
        return "", fmt.tprintf("%s takes no path inside an archive; copy it out", host.run_text(run)), false
    }
    switch &work in waiting.work {
    case Copy_Work:
        return copy_run(waiting, paths, &work)
    case Extract_Work:
        extracted, failure, extracted_ok := archive.extract_into(paths, ui.path_string(&work.folder), work.passwords)
        if !extracted_ok {
            return "", extract_failure_read(waiting, failure), false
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
copy_run :: proc(waiting: ^File_Waiting, paths: []string, work: ^Copy_Work) -> (placed, problem: string, ok: bool) {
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
        return "", extract_failure_read(waiting, failure), false
    }
    return operations.copy(extracted, folder)
}

// The problem's text; an archive that wants a password is kept, for the popup to ask.
@(private = "file")
extract_failure_read :: proc(waiting: ^File_Waiting, failure: archive.Extract_Failure) -> string {
    if password_wanted(failure.problem) {
        waiting.archive_locked = Archive_Lock{strings.clone(failure.archive), failure.problem}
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

