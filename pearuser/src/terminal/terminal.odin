// A shell on a pty. t0 sets the workspace; any tab can be another.
package terminal

import ui "../../../libsc2ui/src"

// (hole terminal-shared :tags pearuser :sev gap) no terminal; figer's terminal.c (libghostty-vt) is not yet a lib both apps use.
Terminal :: struct {
    process: int,
}

draw :: proc(app: ^ui.App, terminal: ^Terminal) {
}
