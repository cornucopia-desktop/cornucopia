// pearuser's answers to the host's hooks.
package pearuser

import "core:strings"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"
import "host"
import "terminal"
import "text"

HOOKS :: host.Hooks {
    folder = proc(host: ^host.Host) -> string { return line_folder(pearuser_from(host)) },
    workspace = proc(host: ^host.Host) -> string { return ui.path_string(&host.workspace) },
    output = proc(host: ^host.Host, line: ^lua.State, text: string) {
        output := &pearuser_from(host).workspace_terminal_output
        strings.write_string(output, text)
        strings.write_byte(output, '\n')
    },
    line_ended = proc(host: ^host.Host, line: ^lua.State) {},
    run_ended = proc(host: ^host.Host) { listings_refresh(pearuser_from(host)) },
    texts = proc(host: ^host.Host) -> []^text.Text {
        found := make([dynamic]^text.Text, context.temp_allocator)
        for &tab in pearuser_from(host).tabs {
            if shown, is_text := tab_text(&tab); is_text {
                append(&found, shown)
            }
        }
        return found[:]
    },
    shown = shown_hook,
    text_at = text_at_hook,
    edited_at = edited_at_hook,
    question_up = proc(host: ^host.Host) -> bool { return pearuser_from(host).question != nil },
    bind_in_scope = proc(app: ^host.Host, bind: host.Bind) -> bool {
        pearuser := pearuser_from(app)
        shown, has_view := shown_view(pearuser)
        return bind_in_scope(pearuser, bind, shown, has_view)
    },
}

// Where a line's bash runs and its relative paths start: the shown tab's folder. The workspace
// terminal's, and that of the grammar tab, which has none, is the workspace. Temp-allocated.
line_folder :: proc(pearuser: ^Pearuser) -> string {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if folder, has_folder := tab_folder(&pearuser.tabs[index]); has_folder {
            return folder
        }
    }
    return ui.path_string(&pearuser.workspace)
}

// Once the workspace terminal has started and is at its prompt, lines' output shows there.
workspace_terminal_output_take :: proc(pearuser: ^Pearuser) {
    if strings.builder_len(pearuser.workspace_terminal_output) > 0 && terminal.print(&pearuser.workspace_terminal, strings.to_string(pearuser.workspace_terminal_output)) == nil {
        strings.builder_reset(&pearuser.workspace_terminal_output)
    }
}
