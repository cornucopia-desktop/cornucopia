// Each workspace's ring of unsaved documents: a file each, under XDG_STATE_HOME, holding the
// document's text and its file's change time when last read or written. A document saved leaves
// it; the last run to write one wins.
package unsaved

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"

ENTRY_BYTES_MAX :: 64 * 1024 * 1024 + 32  // a text, as text.open caps it, and its time

Entry :: struct {
    path:     string,
    written:  time.Time,  // its file's change time the text was edited from
    contents: string,
}

// XDG_STATE_HOME/APP/unsaved/WORKSPACE, else under ~/.local/state. Temp-allocated.
folder :: proc(app, workspace: string) -> (folder: string, found: bool) {
    return ui.path_expand(fmt.tprintf("~/.local/state/%s/unsaved/%s", app, escape(workspace)))
}

write :: proc(folder: string, entry: Entry) -> os.Error {
    problem := os.make_directory_all(folder, os.perm(0o700))
    if problem != nil && problem != .Exist {
        return problem
    }
    text := fmt.tprintf("%d\n%s", time.to_unix_nanoseconds(entry.written), entry.contents)
    return ui.file_replace_with_string(entry_path(folder, entry.path), text)
}

drop :: proc(folder, path: string) {
    os.remove(entry_path(folder, path))
}

// path's entry in folder, if it has one. Temp-allocated.
find :: proc(folder, path: string) -> (entry: Entry, found: bool) {
    file, problem := os.lstat(entry_path(folder, path), context.temp_allocator)
    if problem != nil {
        return
    }
    return entry_read(file)
}

// Every entry in folder; one unreadable is passed over. Temp-allocated.
read :: proc(folder: string) -> []Entry {
    context.allocator = context.temp_allocator
    entries := make([dynamic]Entry)
    files, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
    for file in files {
        if entry, readable := entry_read(file); readable {
            append(&entries, entry)
        }
    }
    return entries[:]
}

// Temp-allocated.
@(private = "file")
entry_read :: proc(file: os.File_Info) -> (entry: Entry, ok: bool) {
    if file.type != .Regular || file.size > ENTRY_BYTES_MAX {
        return
    }
    bytes, problem := os.read_entire_file(file.fullpath, context.temp_allocator)
    nanoseconds, _, contents := strings.partition(string(bytes), "\n")
    written, is_number := strconv.parse_i64(nanoseconds)
    return {unescape(file.name), time.from_nanoseconds(written), contents}, problem == nil && is_number
}

@(private = "file")
entry_path :: proc(folder, path: string) -> string {
    return fmt.tprintf("%s/%s", folder, escape(path))
}

// A path as one file name: % and / as %25 and %2F.
@(private = "file")
escape :: proc(path: string) -> string {
    escaped, _ := strings.replace_all(path, "%", "%25", context.temp_allocator)
    escaped, _ = strings.replace_all(escaped, "/", "%2F", context.temp_allocator)
    return escaped
}

@(private = "file")
unescape :: proc(name: string) -> string {
    path, _ := strings.replace_all(name, "%2F", "/", context.temp_allocator)
    path, _ = strings.replace_all(path, "%25", "%", context.temp_allocator)
    return path
}
