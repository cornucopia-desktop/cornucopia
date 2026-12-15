// An edit a language server or a rename makes, accepted across open texts and files on disk.
package host

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "../helix"
import "../text"

// Every file must be as the edit was made against, else nothing changes; then each open text
// takes its edit as one undo step, and every other file is written. Temp-allocated.
edit_accept :: proc(host: ^Host, edit: helix.Edit) -> (said: string, ok: bool) {
    open := make([]Maybe(^text.Text), len(edit), context.temp_allocator)
    for file, index in edit {
        if shown, is_open := text_of_path(host, file.path); is_open {
            open[index] = shown
            if helix.text(shown.document, context.temp_allocator) != file.before {
                return fmt.tprintf("nothing changed: %s changed since", file.path), false
            }
        } else if !file_unchanged(file.path, file.before) {
            return fmt.tprintf("nothing changed: %s changed since", file.path), false
        }
    }
    for file, index in edit {
        if shown, is_open := open[index].?; is_open {
            text.replace_diffed(shown, file.after)
        } else if problem := ui.file_replace_with_string(file.path, file.after); problem != nil {
            return fmt.tprintf("cannot write %s: %s; the files before it are changed", file.path, os.error_string(problem)), false
        }
    }
    return fmt.tprintf("changed %s", edit_count(edit)), true
}

// How many lines in how many files edit changes, as "7 lines in 3 files". Temp-allocated.
edit_count :: proc(edit: helix.Edit) -> string {
    lines := 0
    for file in edit {
        lines += len(file.lines)
    }
    return fmt.tprintf("%d %s in %d %s", lines, lines == 1 ? "line" : "lines", len(edit), len(edit) == 1 ? "file" : "files")
}

// The open text of path.
@(private = "file")
text_of_path :: proc(host: ^Host, path: string) -> (shown: ^text.Text, ok: bool) {
    wanted := filepath.clean(path, context.temp_allocator) or_else path
    for each in host.hooks.texts(host) {
        held := ui.path_string(&each.path)
        if (filepath.clean(held, context.temp_allocator) or_else held) == wanted {
            return each, true
        }
    }
    return nil, false
}

// Whether the file still holds before; its size is checked first, so a file grown since is never read.
@(private = "file")
file_unchanged :: proc(path, before: string) -> bool {
    info, stat_problem := os.stat(path, context.temp_allocator)
    if stat_problem != nil || info.size != i64(len(before)) {
        return false
    }
    current, read_problem := os.read_entire_file(path, context.temp_allocator)
    return read_problem == nil && string(current) == before
}
