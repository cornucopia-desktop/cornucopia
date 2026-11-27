// Every widget the lib draws, to look at under sc2host: sc2host libsc2ui/build/demo.
package demo

import "core:fmt"
import "core:os"
import "core:strings"
import fields "../../../libsc2fields/src"
import ui ".."
import mu "../../../vendor/microui"

Demo :: struct {
    using app: ui.App,
    clicks:    int,
    checked:   bool,
    level:     mu.Real,
    pressed:   rune,
    lines:     ui.List,
    command:   ui.Command_Line,
    opened:    int,
    typed:     [128]u8,
    typed_length: int,
}

main :: proc() {
    demo := Demo{app = {app_id = "demo", config_path = "fig/global.conf", frame = frame, commands = COMMANDS[:], uses_fields = true}, level = 40}
    os.exit(ui.run(&demo))
}

// :put sets the textbox from the feed or its arguments, :click counts, :typed hands the text on,
// :copy puts it on the clipboard.
COMMANDS := [?]ui.Command {
    {"put", proc(app: ^ui.App, arguments, feed: string) -> (string, bool) {
        demo := (^Demo)(app)
        demo.typed_length = copy(demo.typed[:], feed != "" ? feed : arguments)
        return "", true
    }},
    {"click", proc(app: ^ui.App, arguments, feed: string) -> (string, bool) {
        (^Demo)(app).clicks += 1
        return "", true
    }},
    {"typed", proc(app: ^ui.App, arguments, feed: string) -> (string, bool) {
        demo := (^Demo)(app)
        return string(demo.typed[:demo.typed_length]), true
    }},
    {"copy", proc(app: ^ui.App, arguments, feed: string) -> (string, bool) {
        demo := (^Demo)(app)
        ui.clipboard_set(app, string(demo.typed[:demo.typed_length]))
        return "", true
    }},
}

frame :: proc(app: ^ui.App) {
    demo := (^Demo)(app)
    ctx := app.ctx
    if app.fields != nil {
        fields.fields_set(app.fields, "typed", strings.clone_to_cstring(string(demo.typed[:demo.typed_length]), context.temp_allocator))
        fields.fields_set(app.fields, "clicks", strings.clone_to_cstring(fmt.tprint(demo.clicks), context.temp_allocator))
    }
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
    mu.label(ctx, ":")
    ui.command_line(app, &demo.command)
    if .ACTIVE in mu.treenode(ctx, "Wide and styled text") {
        mu.layout_row(ctx, {-1})
        mu.label(ctx, "日本語のテキスト: wide cells")
        mu.text(ctx, "microui wraps long text by words, measured in cells, so this sentence should break cleanly at the window's right edge.")
    }
    selected := 0
    for chosen in demo.lines.selected {
        selected += chosen ? 1 : 0
    }
    mu.layout_row(ctx, {-1})
    mu.label(ctx, fmt.tprintf("row %d, %d selected, opened %d", demo.lines.cursor + 1, selected, demo.opened))
    mu.layout_row(ctx, {-1}, -1)
    if .SUBMIT in ui.list(app, &demo.lines, 1000, demo, proc(app: ^ui.App, _: ^Demo, index: int) -> ui.Item {
        icons := [?]ui.Icon{ui.Icon_Name("folder"), ui.Icon_App("foot"), ui.Icon_Path("/usr/share/mime/globs2"), nil}
        return {icons[index % len(icons)], fmt.tprintf("line %d  The quick brown fox jumps over the lazy dog", index + 1)}
    }) {
        demo.opened = demo.lines.cursor + 1
    }
}
