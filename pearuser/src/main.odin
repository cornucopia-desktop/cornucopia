// pearuser: files, text and images in tabs, one sc2 program. ws.md has the plan.
package pearuser

import "core:os"
import ui "../../libsc2ui/src"
import "terminal"

Pearuser :: struct {
    using app:     ui.App,
    configuration: Configuration,
    tabs:          [dynamic]Tab,
    shown:         int,  // the tab in the area
    t0:            terminal.Terminal,  // alt+0; its cwd is the workspace
    workspace:     string,
}

main :: proc() {
    if len(os.args) == 2 && os.args[1] == "--install" do os.exit(install())
    if len(os.args) == 2 && os.args[1] == "--uninstall" do os.exit(uninstall())
    pearuser := Pearuser{app = {app_id = "pearuser", config_path = "pearuser/pearuser.conf", frame = frame, config = config_read}}
    os.exit(ui.run(&pearuser))
}

// From the top: path bar, button row, tab row, the area; the sidebar on the left.
// (hole frame-rows :tags pearuser :sev gap) frame draws nothing: no path bar, tab row, area or sidebar.
frame :: proc(app: ^ui.App) {
}

// (hole button-row :tags pearuser :sev gap :needs (config-forms line-run)) the shown tab's view has no buttons; its actions are not drawn or run.
button_row :: proc(pearuser: ^Pearuser) {
}

// alt+1..9 show tabs, alt+0 the terminal, alt+l locks the shown tab.
// (hole tab-keys :tags pearuser :sev gap :needs (frame-rows)) no key does anything.
keys_take :: proc(pearuser: ^Pearuser) {
}

// (hole binds :tags pearuser :sev gap :needs (config-forms line-run)) a bind's chord runs nothing.
binds_take :: proc(pearuser: ^Pearuser) {
}

// Text that parses as a pearuser line is one; else bash runs it in t0. If t0 is still busy after
// 500ms, t0 is shown.
// (hole command-line :tags pearuser :sev gap :needs (line-run tree-sitter-runtime terminal-shared)) the bottom strip takes no text; nothing reaches a line or t0.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
}
