package pearuser

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import lua "vendor:lua/5.4"
import ui "libs:libsc2ui/src"
import "helix"
import "text"
import "host"

// A line waits for the definitions or references it asked for.
Places_Asked :: struct {
    line: ^lua.State,
}

// A line waits for an edit, then for it to be accepted.
Edit_Asked :: struct {
    line: ^lua.State,
}

// A line waits for its tab's text to be formatted.
Formatting_Asked :: struct {
    line: ^lua.State,
    tab:  Tab_Number,
}

// (hole host-language-servers :tags (extract pearuser pome) :sev gap :needs host-popups) start, take and the asked places, formatting and edits walk pearuser.tabs; the host holds the servers and asked lines, texts and the workspace folder from app hooks.
language_servers_start :: proc(pearuser: ^Pearuser) {
    pearuser.language_servers = helix.language_servers_start(language_servers_wake)
    helix.language_servers_workspace(pearuser.language_servers, ui.path_string(&pearuser.workspace))
}

@(private = "file")
language_servers_wake :: proc "c" () {
    context = runtime.default_context()
    ui.wake()
}

// The shown text's completion list takes its keys while the area has them and no field is typed
// in, as a text bind would count.
// (hole host-language-servers) reads pearuser's pane and path bar; the host's binds hook says whether the area has the keys.
completion_keys_take :: proc(pearuser: ^Pearuser) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab || pearuser.pane != .Area || pearuser.path_bar.field.typing || pearuser.command_line.typing {
        return
    }
    if shown, is_text := tab_text(&pearuser.tabs[index]); is_text {
        text.completion_keys_take(pearuser, shown)
    }
}

// Each text's changes go to its servers, and what they say to the status line.
language_servers_take :: proc(pearuser: ^Pearuser) {
    for &tab in pearuser.tabs {
        if shown, is_text := &tab.body.(text.Text); is_text {
            text.sync(shown)
        }
    }
    places_give(pearuser)
    formatting_give(pearuser)
    edit_give(pearuser)
    for message in helix.language_servers_message_take(pearuser.language_servers, context.temp_allocator) {
        host.say(pearuser, message)
    }
}

// The line waiting for places goes on with them, once they came: each PATH:LINE:COLUMN, counted
// from 1.
@(private = "file")
places_give :: proc(pearuser: ^Pearuser) {
    asked, waiting := pearuser.places_asked.?
    if !waiting {
        return
    }
    places, came := helix.language_servers_places_take(pearuser.language_servers)
    if !came {
        return
    }
    pearuser.places_asked = nil
    found := make([]string, len(places), context.temp_allocator)
    for place, index in places {
        found[index] = fmt.tprintf("%s:%d:%d", place.path, place.line + 1, place.column + 1)
    }
    host.line_give(pearuser, asked.line, found)
}

// The line waiting for a format goes on once it came: true when formatted, false when nothing
// formats its text. It fails when formatting failed, or its tab no longer holds a text.
@(private = "file")
formatting_give :: proc(pearuser: ^Pearuser) {
    asked, waiting := pearuser.formatting_asked.?
    if !waiting {
        return
    }
    formatted_text: ^text.Text
    is_text := false
    if index, open := tab_numbered(pearuser, asked.tab); open {
        formatted_text, is_text = tab_text(&pearuser.tabs[index])
    }
    if !is_text {
        pearuser.formatting_asked = nil
        host.line_fail(pearuser, asked.line, "not formatted: its tab closed")
        return
    }
    reply, came := text.format_take(formatted_text)
    if !came {
        return
    }
    pearuser.formatting_asked = nil
    switch answer in reply {
    case helix.Formatted:
        host.line_give(pearuser, asked.line, true)
    case helix.Untaken:
        host.line_give(pearuser, asked.line, false)
    case helix.Failed:
        host.line_fail(pearuser, asked.line, string(answer))
    }
}

// Once the edit asked for came, the picker lists its lines to accept, while no popup is up; the
// line fails when nothing takes the request, or nothing would change.
@(private = "file")
edit_give :: proc(pearuser: ^Pearuser) {
    asked, waiting := pearuser.edit_asked.?
    if !waiting || popup_up(pearuser) {
        return
    }
    reply, came := helix.language_servers_edit_take(pearuser.language_servers, context.temp_allocator)
    if !came {
        return
    }
    pearuser.edit_asked = nil
    switch answer in reply {
    case helix.Edit:
        if len(answer) == 0 {
            host.line_fail(pearuser, asked.line, "nothing to change")
            return
        }
        picker_open_edit(pearuser, answer, asked.line)
    case helix.Untaken:
        host.line_fail(pearuser, asked.line, "no language server takes this here")
    case helix.Failed:
        host.line_fail(pearuser, asked.line, string(answer))
    }
}

// Every file must be as the edit was made against, else nothing changes; then each open text
// takes its edit as one undo step, and every other file is written. Temp-allocated.
edit_accept :: proc(pearuser: ^Pearuser, edit: helix.Edit) -> (said: string, ok: bool) {
    open := make([]Maybe(^text.Text), len(edit), context.temp_allocator)
    for file, index in edit {
        if shown, is_open := text_of_path(pearuser, file.path); is_open {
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

// The text tab of path, when one is open.
@(private = "file")
text_of_path :: proc(pearuser: ^Pearuser, path: string) -> (shown: ^text.Text, ok: bool) {
    wanted := filepath.clean(path, context.temp_allocator) or_else path
    for &tab in pearuser.tabs {
        each, is_text := &tab.body.(text.Text)
        if !is_text {
            continue
        }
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
