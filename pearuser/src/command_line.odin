// What a command line runs: a pearline line, or bash in the workspace terminal.
package pearuser

import "core:fmt"
import "core:time"
import ui "libs:libsc2ui/src"
import "host"
import "terminal"

BASH_SHOW_AFTER :: 500 * time.Millisecond

// A pearline line or bash, as config says. Bash runs in the workspace terminal; if it is still
// busy after BASH_SHOW_AFTER, it is shown.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
    switch pearuser.settings.language {
    case .Pearline:
        host.line_start(pearuser, line)
    case .Bash:
        if refusal, refused := terminal.run(&pearuser.workspace_terminal, line).?; refused {
            host.say(pearuser, fmt.tprintf("the workspace terminal cannot run it: %s", terminal.REFUSAL_TEXTS[refusal]))
            return
        }
        ui.timer_set(&pearuser.bash_check, BASH_SHOW_AFTER)
    }
}

// Once the bash run has had its time, the workspace terminal is shown if it is still busy.
bash_check_take :: proc(pearuser: ^Pearuser) {
    if !ui.timer_take(&pearuser.bash_check) {
        return
    }
    if terminal.busy(&pearuser.workspace_terminal) {
        pearuser.shown = Workspace_Terminal{}
    }
}
