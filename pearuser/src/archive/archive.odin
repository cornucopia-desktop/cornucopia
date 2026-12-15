// An archive read, and a file of one extracted, each on a thread of its own through hatchzip. A
// listing goes into the archive once it is read.
package archive

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "libs:libsc2ui/src"
import "../hz"

// Until done is set, only its thread touches items and problem.
// (hole path-fixed) Read and Extraction clone path, archive, inner and folder; Paths.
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
    percent:                u8,  // by bytes, set by its thread
    percent_said:           u8,  // the last one in the status line
    problem:                hz.Error,
    message:                string,
    done:                   bool,
}

// (hole job-slots) new(Read) here and new(Extraction) below, with cloned paths; slots in a fixed pool holding Paths.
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
        report :: proc "c" (data: rawptr, index: uint, percent: u8, state: hz.State) {
            context = runtime.default_context()
            if state == .Progress {
                sync.atomic_store(&(^Extraction)(data).percent, percent)
                ui.wake()
            }
        }
        problem, message := extract_with(extraction.archive, extraction.password, {extraction.inner}, extraction.folder, report, extraction)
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

extraction_percent :: proc(extraction: ^Extraction) -> u8 {
    return sync.atomic_load(&extraction.percent)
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

// The archive file an absolute path runs through, and the path inside it.
path_split :: proc(path: string) -> (file, inner: string, inside: bool) {
    if !strings.has_prefix(path, "/") {
        return
    }
    for index in 1 ..< len(path) {
        if path[index] != '/' {
            continue
        }
        if os.is_file(path[:index]) {
            return path[:index], path[index + 1:], true
        }
        if !os.is_dir(path[:index]) {
            return
        }
    }
    return
}

path_inside :: proc(path: string) -> bool {
    _, _, inside := path_split(path)
    return inside
}

Extract_Failure :: struct {
    archive: string,
    problem: hz.Error,
    message: string,
}

// paths, each one inside an archive swapped for its copy extracted under folder, a folder of its
// own per archive. Blocks. Temp-allocated.
paths_extract :: proc(paths: []string, folder: string, passwords: map[string]string) -> (extracted: []string, failure: Extract_Failure, ok: bool) {
    extracted = slice.clone(paths, context.temp_allocator)
    for group in groups_make(paths, archive_through) {
        into, made := os.make_directory_temp(folder, "*", context.temp_allocator)
        if made != nil {
            return extracted, {group.file, .Failed, fmt.tprintf("cannot make a folder to extract into: %s", os.error_string(made))}, false
        }
        picks := make([]string, len(group.indexes), context.temp_allocator)
        for index, pick in group.indexes {
            picks[pick] = inner_path(group.file, paths[index])
        }
        if problem, message := extract_with(group.file, password_find(passwords, group.file), picks, into, report_none, nil); problem != .None {
            return extracted, {group.file, problem, message}, false
        }
        for index, pick in group.indexes {
            extracted[index] = filepath.join({into, filepath.base(picks[pick])}, context.temp_allocator) or_else ""
        }
    }
    return extracted, {}, true
}

// Each archive file whole, and each path inside one, extracted into folder, which is made if it
// is not there. A name already in folder stops it before anything is extracted. Where each now
// is. Blocks. Temp-allocated.
extract_into :: proc(paths: []string, folder: string, passwords: map[string]string) -> (placed: []string, failure: Extract_Failure, ok: bool) {
    for path in paths {
        if _, found := archive_whole_or_through(path); !found {
            return nil, {path, .Failed, "not an archive, or a path inside one"}, false
        }
    }
    groups := groups_make(paths, archive_whole_or_through)
    picks := make([][]string, len(groups), context.temp_allocator)
    targets := make([dynamic]string, context.temp_allocator)
    for group, number in groups {
        password := password_find(passwords, group.file)
        group_picks := make([dynamic]string, context.temp_allocator)
        for index in group.indexes {
            if paths[index] != group.file {
                append(&group_picks, inner_path(group.file, paths[index]))
                continue
            }
            tops, problem := tops_read(group.file, password)
            if problem != .None {
                return nil, {group.file, problem, "cannot be read"}, false
            }
            append(&group_picks, ..tops)
        }
        picks[number] = group_picks[:]
        for pick in group_picks {
            target := filepath.join({folder, filepath.base(pick)}, context.temp_allocator) or_else ""
            if os.exists(target) {
                return nil, {group.file, .Failed, fmt.tprintf("%s is there already", target)}, false
            }
            if slice.contains(targets[:], target) {
                return nil, {group.file, .Failed, fmt.tprintf("two of the paths are called %s", filepath.base(pick))}, false
            }
            append(&targets, target)
        }
    }
    if made := os.make_directory_all(folder); made != nil && made != .Exist {
        return nil, {folder, .Failed, fmt.tprintf("cannot make %s: %s", folder, os.error_string(made))}, false
    }
    for group, number in groups {
        if problem, message := extract_with(group.file, password_find(passwords, group.file), picks[number], folder, report_none, nil); problem != .None {
            return nil, {group.file, problem, message}, false
        }
    }
    return targets[:], {}, true
}

// Paths that run through one archive, in the order first seen.
@(private = "file")
Archive_Group :: struct {
    file:    string,
    indexes: [dynamic]int,  // into the paths
}

// Temp-allocated.
@(private = "file")
groups_make :: proc(paths: []string, archive_of: proc(path: string) -> (file: string, found: bool)) -> [dynamic]Archive_Group {
    groups := make([dynamic]Archive_Group, context.temp_allocator)
    paths_loop: for path, index in paths {
        file := archive_of(path) or_continue
        for &group in groups {
            if group.file == file {
                append(&group.indexes, index)
                continue paths_loop
            }
        }
        group := Archive_Group{file, make([dynamic]int, context.temp_allocator)}
        append(&group.indexes, index)
        append(&groups, group)
    }
    return groups
}

@(private = "file")
archive_through :: proc(path: string) -> (file: string, found: bool) {
    file, _, found = path_split(path)
    return
}

// A file on disk is taken for an archive whole.
@(private = "file")
archive_whole_or_through :: proc(path: string) -> (file: string, found: bool) {
    if os.is_file(path) {
        return path, true
    }
    return archive_through(path)
}

// The names at the archive's root. Temp-allocated.
@(private = "file")
tops_read :: proc(file: string, password: Maybe(string)) -> (tops: []string, problem: hz.Error) {
    items: []hz.Item
    if text, given := password.?; given {
        items, problem = hz.list_with_password(file, text, context.temp_allocator)
    } else {
        items, problem = hz.list(file, context.temp_allocator)
    }
    if problem != .None {
        return
    }
    names := make([dynamic]string, context.temp_allocator)
    seen := make(map[string]bool, context.temp_allocator)
    for item in items {
        top, _, _ := strings.partition(item.path, "/")
        if top != "" && top not_in seen {
            seen[top] = true
            append(&names, top)
        }
    }
    return names[:], .None
}

@(private = "file")
password_find :: proc(passwords: map[string]string, file: string) -> Maybe(string) {
    if password, held := passwords[file]; held {
        return password
    }
    return nil
}

@(private = "file")
report_none :: proc "c" (data: rawptr, index: uint, percent: u8, state: hz.State) {}

// message is temp-allocated.
@(private = "file")
extract_with :: proc(archive: string, password: Maybe(string), picks: []string, folder: string, report: hz.Report, data: rawptr) -> (problem: hz.Error, message: string) {
    if text, given := password.?; given {
        return hz.extract_with_password(archive, text, picks, folder, report, data)
    }
    return hz.extract(archive, picks, folder, report, data)
}

@(private = "file")
// (hole passwords-fixed) a password cloned per read and extraction; a ui.Secret by value.
password_clone :: proc(password: Maybe(string)) -> Maybe(string) {
    if text, given := password.?; given {
        return strings.clone(text)
    }
    return nil
}

@(private = "file")
password_delete :: proc(password: Maybe(string)) {
    if text, given := password.?; given {
        ui.secret_copy_delete(text)
    }
}
