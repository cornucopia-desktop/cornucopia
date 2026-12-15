package pearuser

import "base:runtime"
import "core:fmt"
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

// (hole host-language-servers :tags (extract pearuser pome) :sev gap) start, take and the asked places, formatting and edits walk pearuser.tabs; the host holds the servers and asked lines, texts and the workspace folder from app hooks.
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
        host.picker_open_edit(pearuser, answer, asked.line)
    case helix.Untaken:
        host.line_fail(pearuser, asked.line, "no language server takes this here")
    case helix.Failed:
        host.line_fail(pearuser, asked.line, string(answer))
    }
}

