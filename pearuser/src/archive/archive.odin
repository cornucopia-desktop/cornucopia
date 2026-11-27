// An archive read, and a file of one extracted, each on a thread of its own through hatchzip. A
// listing goes into the archive once it is read.
package archive

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "../../../libsc2ui/src"
import "../hz"

// Until done is set, only its thread touches items and problem.
Read :: struct {
    path:     string,
    password: Maybe(string),
    items:   []hz.Item,
    problem: hz.Error,
    done:    bool,
}

// A file of an archive, extracted into a folder of its own. Until done is set, only its thread
// touches problem and message.
Extraction :: struct {
    archive, inner, folder: string,
    password:               Maybe(string),
    problem:                hz.Error,
    message:                string,
    done:                   bool,
}

read_start :: proc(path: string, password: Maybe(string)) -> ^Read {
    read := new(Read)
    read^ = {path = strings.clone(path), password = password_clone(password)}
    thread.create_and_start_with_poly_data(read, proc(read: ^Read) {
        if password, given := read.password.?; given {
            read.items, read.problem = hz.list_with_password(read.path, password)
        } else {
            read.items, read.problem = hz.list(read.path)
        }
        free_all(context.temp_allocator)
        sync.atomic_store(&read.done, true)
        ui.wake()
    }, self_cleanup = true)
    return read
}

read_done :: proc(read: ^Read) -> bool {
    return sync.atomic_load(&read.done)
}

read_free :: proc(read: ^Read) {
    hz.items_delete(read.items)
    delete(read.path)
    password_delete(read.password)
    free(read)
}

// Why a read failed. Temp-allocated.
refusal :: proc(read: ^Read) -> string {
    name := filepath.base(read.path)
    switch read.problem {
    case .Failed:
        return fmt.tprintf("%s is not an archive hatchzip reads", name)
    case .Password:
        return fmt.tprintf("%s needs a password", name)
    case .Wrong_Password:
        return fmt.tprintf("wrong password for %s", name)
    case .None:
    }
    return ""
}

// path is under the archive's own; the file is extracted under folder.
extraction_start :: proc(archive, path, folder: string, password: Maybe(string)) -> ^Extraction {
    extraction := new(Extraction)
    extraction^ = {archive = strings.clone(archive), inner = strings.clone(inner_path(archive, path)), folder = strings.clone(folder), password = password_clone(password)}
    thread.create_and_start_with_poly_data(extraction, proc(extraction: ^Extraction) {
        // (hole extraction-progress :tags pearuser :sev gap) hz's percent is dropped; a big file shows only "extracting x…".
        report :: proc "c" (data: rawptr, index: uint, percent: u8, state: hz.State) {}
        problem: hz.Error
        message: string
        if password, given := extraction.password.?; given {
            problem, message = hz.extract_with_password(extraction.archive, password, {extraction.inner}, extraction.folder, report, nil)
        } else {
            problem, message = hz.extract(extraction.archive, {extraction.inner}, extraction.folder, report, nil)
        }
        extraction.problem, extraction.message = problem, strings.clone(message)
        free_all(context.temp_allocator)
        sync.atomic_store(&extraction.done, true)
        ui.wake()
    }, self_cleanup = true)
    return extraction
}

extraction_done :: proc(extraction: ^Extraction) -> bool {
    return sync.atomic_load(&extraction.done)
}

// Where the file is now. Temp-allocated.
extraction_path :: proc(extraction: ^Extraction) -> string {
    return filepath.join({extraction.folder, filepath.base(extraction.inner)}, context.temp_allocator) or_else ""
}

extraction_free :: proc(extraction: ^Extraction) {
    delete(extraction.archive)
    delete(extraction.inner)
    delete(extraction.folder)
    delete(extraction.message)
    password_delete(extraction.password)
    free(extraction)
}

// path, a path under archive's own, as the archive stores it.
inner_path :: proc(archive, path: string) -> string {
    return strings.trim_prefix(strings.trim_prefix(path, archive), "/")
}

@(private = "file")
password_clone :: proc(password: Maybe(string)) -> Maybe(string) {
    if text, given := password.?; given {
        return strings.clone(text)
    }
    return nil
}

@(private = "file")
password_delete :: proc(password: Maybe(string)) {
    if text, given := password.?; given {
        delete(text)
    }
}
