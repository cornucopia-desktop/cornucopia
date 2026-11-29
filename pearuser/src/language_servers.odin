package pearuser

import "base:runtime"
import "core:fmt"
import lua "vendor:lua/5.4"
import ui "figlibs:libsc2ui/src"
import "helix"
import "text"

// A line waits for the definitions or references it asked for.
Places_Asked :: struct {
    line: ^lua.State,
}

language_servers_start :: proc(pearuser: ^Pearuser) {
    pearuser.language_servers = helix.language_servers_start(language_servers_wake)
    helix.language_servers_workspace(pearuser.language_servers, pearuser.workspace)
}

@(private = "file")
language_servers_wake :: proc "c" () {
    context = runtime.default_context()
    ui.wake()
}

// The shown text's completion list takes its keys while the area has them and no field is typed
// in, as a text bind would count.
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
    for message in helix.language_servers_message_take(pearuser.language_servers, context.temp_allocator) {
        say(pearuser, message)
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
    line_give(pearuser, asked.line, found)
}
