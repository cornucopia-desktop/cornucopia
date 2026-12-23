// Presses the mouse at one place in a text view of 20 by 10 cells and lets go at another, a frame
// each, and prints the selection's anchor and head, in chars.
// Usage: helper <text> <x> <y> <x> <y>
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import mu "../../../vendor/microui"
import "libs:libsc2ui/src/sc2"
import ui "libs:libsc2ui/src"
import "../../../pearuser/src/helix"
import "../../../pearuser/src/text"

main :: proc() {
    ctx := new(mu.Context)
    mu.init(ctx)
    ctx.text_width = proc(font: mu.Font, text: string) -> i32 { return i32(len(text)) }
    ctx.text_height = proc(font: mu.Font) -> i32 { return 1 }
    ctx.style.padding = 0
    app := ui.App{ctx = ctx, screen = new(sc2.Screen)}
    shown: text.Text
    text.open_contents(&shown, "mouse.txt", os.args[1])
    places: [4]i32
    for &place, index in places {
        given, _ := strconv.parse_int(os.args[2 + index])
        place = i32(given)
    }

    mu.input_mouse_move(ctx, places[0], places[1])
    frame(&app, &shown)
    frame(&app, &shown)  // the window under the mouse is known from the frame before
    mu.input_mouse_down(ctx, places[0], places[1], .LEFT)
    frame(&app, &shown)
    mu.input_mouse_move(ctx, places[2], places[3])
    frame(&app, &shown)
    mu.input_mouse_up(ctx, places[2], places[3], .LEFT)
    frame(&app, &shown)
    range := helix.range(shown.document, helix.primary(shown.document))
    fmt.println(range.anchor, range.head)
}

frame :: proc(app: ^ui.App, shown: ^text.Text) {
    mu.begin(app.ctx)
    if mu.begin_window(app.ctx, "window", {0, 5, 20, 10}, {.NO_TITLE, .NO_RESIZE, .NO_SCROLL}) {
        text.draw(app, shown)
        mu.end_window(app.ctx)
    }
    mu.end(app.ctx)
}
