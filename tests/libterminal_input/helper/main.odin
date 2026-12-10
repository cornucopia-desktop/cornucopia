// A terminal whose $SHELL sets its modes, writes `ready`, then keeps what it is sent. Each key below
// is encoded and printed in hex, one a line; then a left-button drag and a bare move go to the
// shell. Usage: SHELL=<program> helper
package main

import "core:fmt"
import "core:time"
import libterminal "libs:libterminal/src"

COLUMNS :: 20
ROWS :: 4

KEYS := [?]struct {
    key:       libterminal.Key,
    modifiers: libterminal.Modifiers,
}{
    {.Left, {}}, {.Left, {.Ctrl}}, {.Enter, {}}, {.Enter, {.Ctrl}}, {.Enter, {.Shift}},
    {.Tab, {.Shift}}, {.Backspace, {}}, {.Delete, {}},
}

main :: proc() {
    terminal := libterminal.Terminal{handle = libterminal.open(COLUMNS, ROWS, "/")}
    cells := make([]libterminal.Cell, COLUMNS * ROWS)
    for libterminal.wait(terminal.handle) {
        view := libterminal.View{cells = raw_data(cells)}
        libterminal.view_take(terminal.handle, &view)
        if cells[0].codepoint == 'r' {
            break
        }
    }
    for entry in KEYS {
        bytes: [64]u8
        written := libterminal.key_encode(terminal.handle, entry.key, entry.modifiers, raw_data(bytes[:]), len(bytes))
        for byte in bytes[:written] {
            fmt.printf("%02x", byte)
        }
        fmt.println()
    }
    libterminal.mouse_report(terminal.handle, .Press, .Left, {}, 2, 1)
    libterminal.mouse_report(terminal.handle, .Motion, .Left, {}, 3, 1)
    libterminal.mouse_report(terminal.handle, .Motion, .Left, {}, 3, 1)
    libterminal.mouse_report(terminal.handle, .Release, .Left, {}, 3, 1)
    libterminal.mouse_report(terminal.handle, .Motion, .None, {}, 4, 1)
    time.sleep(500 * time.Millisecond)  // for the shell to keep it all
}
