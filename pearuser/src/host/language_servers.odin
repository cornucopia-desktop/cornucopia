// The language servers, and lines waiting on what they answer.
package host

import "base:runtime"
import "core:fmt"
import lua "vendor:lua/5.4"
import ui "libs:libsc2ui/src"
import "../helix"
import "../text"

// A line waits for the definitions or references it asked for.
Places_Asked :: struct {
    line: ^lua.State,
}

// A line waits for an edit, then for it to be accepted.
Edit_Asked :: struct {
    line: ^lua.State,
}

// A line waits for a text to be formatted: the text_open id of it.
Formatting_Asked :: struct {
    line: ^lua.State,
    text: u64,
}

language_servers_start :: proc(host: ^Host) {
    host.language_servers = helix.language_servers_start(language_servers_wake)
    helix.language_servers_workspace(host.language_servers, ui.path_string(&host.workspace))
}

@(private = "file")
language_servers_wake :: proc "c" () {
    context = runtime.default_context()
    ui.wake()
}

// Each text's changes go to its servers, and what they say to the status line.
language_servers_take :: proc(host: ^Host) {
    for shown in host.hooks.texts(host) {
        text.sync(shown)
    }
    places_give(host)
    formatting_give(host)
    edit_give(host)
    for message in helix.language_servers_message_take(host.language_servers, context.temp_allocator) {
        say(host, message)
    }
}

// The line waiting for places goes on with them, once they came: each PATH:LINE:COLUMN, counted
// from 1.
@(private = "file")
places_give :: proc(host: ^Host) {
    asked, waiting := host.places_asked.?
    if !waiting {
        return
    }
    places, came := helix.language_servers_places_take(host.language_servers)
    if !came {
        return
    }
    host.places_asked = nil
    found := make([]string, len(places), context.temp_allocator)
    for place, index in places {
        found[index] = fmt.tprintf("%s:%d:%d", place.path, place.line + 1, place.column + 1)
    }
    line_give(host, asked.line, found)
}

// The line waiting for a format goes on once it came: true when formatted, false when nothing
// formats its text. It fails when formatting failed, or its tab no longer holds a text.
@(private = "file")
formatting_give :: proc(host: ^Host) {
    asked, waiting := host.formatting_asked.?
    if !waiting {
        return
    }
    formatted_text, open := text_opened(host, asked.text)
    if !open {
        host.formatting_asked = nil
        line_fail(host, asked.line, "not formatted: its text closed")
        return
    }
    reply, came := text.format_take(formatted_text)
    if !came {
        return
    }
    host.formatting_asked = nil
    switch answer in reply {
    case helix.Formatted:
        line_give(host, asked.line, true)
    case helix.Untaken:
        line_give(host, asked.line, false)
    case helix.Failed:
        line_fail(host, asked.line, string(answer))
    }
}

// Once the edit asked for came, the picker lists its lines to accept, while no popup is up; the
// line fails when nothing takes the request, or nothing would change.
@(private = "file")
edit_give :: proc(host: ^Host) {
    asked, waiting := host.edit_asked.?
    if !waiting || popup_up(host) {
        return
    }
    reply, came := helix.language_servers_edit_take(host.language_servers, context.temp_allocator)
    if !came {
        return
    }
    host.edit_asked = nil
    switch answer in reply {
    case helix.Edit:
        if len(answer) == 0 {
            line_fail(host, asked.line, "nothing to change")
            return
        }
        picker_open_edit(host, answer, asked.line)
    case helix.Untaken:
        line_fail(host, asked.line, "no language server takes this here")
    case helix.Failed:
        line_fail(host, asked.line, string(answer))
    }
}

// The open text of a text_open id.
@(private = "file")
text_opened :: proc(host: ^Host, id: u64) -> (shown: ^text.Text, open: bool) {
    for each in host.hooks.texts(host) {
        if each.id == id {
            return each, true
        }
    }
    return
}
