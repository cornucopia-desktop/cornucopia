package pearuser

import "base:runtime"
import ui "figlibs:libsc2ui/src"
import "helix"
import "text"

language_servers_start :: proc(pearuser: ^Pearuser) {
    pearuser.language_servers = helix.language_servers_start(language_servers_wake)
    helix.language_servers_workspace(pearuser.language_servers, pearuser.workspace)
}

@(private = "file")
language_servers_wake :: proc "c" () {
    context = runtime.default_context()
    ui.wake()
}

// Each text's changes go to its servers, and what they say to the status line.
language_servers_take :: proc(pearuser: ^Pearuser) {
    for &tab in pearuser.tabs {
        if shown, is_text := &tab.body.(text.Text); is_text {
            text.sync(shown)
        }
    }
    for message in helix.language_servers_message_take(pearuser.language_servers, context.temp_allocator) {
        say(pearuser, message)
    }
}
