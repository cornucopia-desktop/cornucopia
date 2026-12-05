// A terminal whose $SHELL writes `ready`, then keeps what it is sent. Each paste below is made on
// it, and whether it was sent printed, one a line. Usage: SHELL=<program> helper
package main

import "core:fmt"
import "core:strings"
import "core:time"
import libterminal "libs:libterminal/src"

COLUMNS :: 20
ROWS :: 4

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
    fmt.println(libterminal.paste(&terminal, bytes("echo hi")))
    fmt.println(libterminal.paste(&terminal, bytes("ls\n")))
    fmt.println(libterminal.paste(&terminal, bytes("a\x1b[201~b")))
    fmt.println(libterminal.paste(&terminal, bytes("")))
    libterminal.paste_unsafe(&terminal, bytes("x\ny"))
    time.sleep(500 * time.Millisecond)  // for the shell to keep it all
}

bytes :: proc(text: string) -> []u8 {
    return transmute([]u8)strings.clone(text)
}
