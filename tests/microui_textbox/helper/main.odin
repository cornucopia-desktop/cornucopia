// Types each text into one textbox, a frame each, and prints what it holds after.
// Usage: helper <text>...
package main

import "core:fmt"
import "core:os"
import mu "../../../vendor/microui"

main :: proc() {
    ctx := new(mu.Context)
    mu.init(ctx)
    ctx.text_width = proc(font: mu.Font, text: string) -> i32 { return i32(len(text)) }
    ctx.text_height = proc(font: mu.Font) -> i32 { return 1 }
    buffer: [64]u8
    length: int
    for text in os.args[1:] {
        mu.begin(ctx)
        if mu.begin_window(ctx, "window", {0, 0, 100, 100}) {
            mu.set_focus(ctx, mu.get_id(ctx, uintptr(&buffer[0])))
            mu.input_text(ctx, text)
            mu.textbox(ctx, buffer[:], &length)
            mu.end_window(ctx)
        }
        mu.end(ctx)
        fmt.println(string(buffer[:length]))
    }
}
