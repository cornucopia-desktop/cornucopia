// Every widget the lib draws, to look at under sc2host: sc2host libsc2ui/build/demo.
package demo

import "core:fmt"
import "core:os"
import ui ".."
import mu "../../vendor/microui"

Demo :: struct {
    using app: ui.App,
    clicks:    int,
    checked:   bool,
    level:     mu.Real,
    pressed:   rune,
    typed:     [128]u8,
    typed_length: int,
}

main :: proc() {
    demo := Demo{app = {app_id = "demo", frame = frame}, level = 40}
    os.exit(ui.run(&demo))
}

frame :: proc(app: ^ui.App) {
    demo := (^Demo)(app)
    ctx := app.ctx
    mu.layout_row(ctx, {-1})
    mu.label(ctx, fmt.tprintf("libsc2ui demo: %d by %d cells", app.screen.columns, app.screen.rows))
    mu.layout_row(ctx, {10, 10, 14, -1})
    if .SUBMIT in mu.button(ctx, "Click") {
        demo.clicks += 1
    }
    if .SUBMIT in mu.button(ctx, "Reset") {
        demo.clicks = 0
    }
    mu.checkbox(ctx, "Checked", &demo.checked)
    mu.label(ctx, fmt.tprintf("clicks %d, checked %v", demo.clicks, demo.checked))
    mu.layout_row(ctx, {2, 2, 2, 2, 2, 2, -1})
    for glyph in "+−×▶■★" {
        if .SUBMIT in ui.glyph_button(app, glyph) {
            demo.pressed = glyph
        }
    }
    mu.label(ctx, fmt.tprintf("last pressed %c", demo.pressed == 0 ? ' ' : demo.pressed))
    mu.layout_row(ctx, {8, -1})
    mu.label(ctx, "Level")
    mu.slider(ctx, &demo.level, 0, 100)
    mu.label(ctx, "Type")
    mu.textbox(ctx, demo.typed[:], &demo.typed_length)
    if .ACTIVE in mu.treenode(ctx, "Wide and styled text") {
        mu.layout_row(ctx, {-1})
        mu.label(ctx, "日本語のテキスト: wide cells")
        mu.text(ctx, "microui wraps long text by words, measured in cells, so this sentence should break cleanly at the window's right edge.")
    }
    mu.layout_row(ctx, {-1}, -1)
    mu.begin_panel(ctx, "lines")
    mu.layout_row(ctx, {-1})
    for line in 1 ..= 200 {
        mu.label(ctx, fmt.tprintf("line %d  The quick brown fox jumps over the lazy dog", line))
    }
    mu.end_panel(ctx)
}
