// pearuser's answers to the host's line hooks. Lines themselves are the host's.
package pearuser

import "core:strings"
import ui "libs:libsc2ui/src"
import "host"
import "terminal"

HOOKS :: host.Hooks {
    folder = proc(host: ^host.Host) -> string { return line_folder(pearuser_from(host)) },
    output = proc(host: ^host.Host, text: string) {
        output := &pearuser_from(host).workspace_terminal_output
        strings.write_string(output, text)
        strings.write_byte(output, '\n')
    },
    run_ended = proc(host: ^host.Host) { listings_refresh(pearuser_from(host)) },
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
