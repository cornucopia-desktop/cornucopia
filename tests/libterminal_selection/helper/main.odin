// A terminal whose $SHELL writes two lines and `ready`, then waits. Each gesture is done on it with
// the left button, and its selection printed as `<gesture>: "text"`, quoted, or `<gesture>: none`.
// Usage: SHELL=<program> helper
package main

import "core:fmt"
import libterminal "libs:libterminal/src"

COLUMNS :: 20
ROWS :: 4

Point :: struct {
    column, row: u16,
}

main :: proc() {
    handle := libterminal.open(COLUMNS, ROWS, "/")
    cells := make([]libterminal.Cell, COLUMNS * ROWS)
    for libterminal.wait(handle) {
        view := libterminal.View{cells = raw_data(cells)}
        libterminal.view_take(handle, &view)
        if cells[2 * COLUMNS].codepoint == 'r' {
            break
        }
    }

    drag(handle, "drag right", {0, 0}, {4, 0})
    drag(handle, "drag left", {10, 0}, {6, 0})
    drag(handle, "drag across rows", {2, 0}, {3, 1})
    drag(handle, "drag beyond the view", {0, 0}, {4, 60000})
    click(handle, {8, 1})
    click(handle, {8, 1})
    show(handle, "double click")
    click(handle, {8, 1})
    show(handle, "triple click")
    click(handle, {1, 1})
    show(handle, "click after a selection")
    click(handle, {0, 60000})
    show(handle, "click beyond the view")

    view := libterminal.View{cells = raw_data(cells)}
    drag(handle, "drag for the view", {0, 0}, {4, 0})
    libterminal.view_take(handle, &view)
    marks: [8]u8
    for &mark, column in marks {
        mark = cells[column].flags & libterminal.SELECTED != 0 ? '1' : '0'
    }
    fmt.printfln("selected cells: %s", string(marks[:]))
}

click :: proc(handle: ^libterminal.Handle, at: Point) {
    libterminal.select_press(handle, at.column, at.row)
    libterminal.select_release(handle, at.column, at.row)
}

drag :: proc(handle: ^libterminal.Handle, gesture: string, from, to: Point) {
    libterminal.select_press(handle, from.column, from.row)
    libterminal.select_drag(handle, to.column, to.row)
    libterminal.select_release(handle, to.column, to.row)
    show(handle, gesture)
}

show :: proc(handle: ^libterminal.Handle, gesture: string) {
    text: [^]u8
    length: uint
    if !libterminal.selection_text(handle, &text, &length) {
        fmt.printfln("%s: none", gesture)
        return
    }
    fmt.printfln("%s: %q", gesture, string(text[:length]))
    libterminal.text_free(text, length)
}
