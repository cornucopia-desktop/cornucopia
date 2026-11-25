// What every fig app links: one sc2 screen, microui laid out in cells, and fields if asked for.
// Workstream U in ../ws.md has the plan.
package ui

import fields "../libsc2fields/odin"
import mu "../vendor/microui"
import "sc2"

App :: struct {
    app_id:   string,
    surface:  Surface,              // where sc2host shows the app; the zero value is a window
    frame:    proc(app: ^App),  // the app's widgets, inside the full window; runs each tick
    commands: []Command,        // what its `:` line and plumer's :send can run
    font:     string,           // the font file glyph images use; empty for sc2's default
    uses_fields: bool,          // opens the fields memfd and takes inbox lines
    ctx:      ^mu.Context,
    screen:   ^sc2.Screen,
    fields:   ^fields.Fields,   // nil when unused or the memfd could not be made
}

// sc2's placement fields, read once at the first commit; vendor/sc2/include/contract.md has the rules.
Surface :: struct {
    kind, position:  u8,   // sc2.SURFACE_, sc2.POSITION_
    columns, rows:   u16,
}

// The lib's own state. microui's callbacks get only ctx, and find the rest from it.
State :: struct {
    ctx:       mu.Context,
    app:       ^App,
    input:     Input,
    picture:   Picture,
    images:    Images,
    theme:     Theme,
    clipboard: Clipboard,
}

// Returns the exit code.
run :: proc(app: ^App) -> int {
    screen := sc2.open()
    if screen == nil {
        return 1
    }
    copy(screen.app_id[:len(screen.app_id) - 1], app.app_id)  // before the first tick, for window rules
    screen.surface_kind, screen.surface_position = app.surface.kind, app.surface.position
    screen.surface_columns, screen.surface_rows = app.surface.columns, app.surface.rows
    state := new(State)
    state.app = app
    ctx := &state.ctx
    mu.init(ctx)
    ctx.draw_frame = draw_frame
    ctx.text_width = text_width
    ctx.text_height = text_height
    ctx.style.size = {10, 1}
    ctx.style.padding = 0
    ctx.style.spacing = {1, 0}
    ctx.style.indent = 2
    ctx.style.title_height = 1
    ctx.style.footer_height = 1
    ctx.style.scrollbar_size = 1
    ctx.style.thumb_size = 1
    ctx.style.scroll_steps = 8  // eighths, which sc2 scrolls smoothly
    app.ctx, app.screen = ctx, screen
    if app.uses_fields {
        app.fields = fields.fields_open()
    }
    theme_open(&state.theme, app.app_id)
    clipboard_open(state)

    for sc2.tick(screen) != 0 {
        input_feed(&state.input, ctx, screen, &state.picture)
        clipboard_feed(state)
        theme_take(&state.theme)
        screen.font_size = state.theme.size
        images_begin(&state.images, app)
        inbox_take(app)
        colors_from_palette(ctx, state.theme.themed ? state.theme.palette : screen.host_palette)
        mu.begin(ctx)
        window := mu.Rect{0, 0, i32(screen.columns), i32(screen.rows)}
        mu.get_container(ctx, "main").rect = window
        if mu.begin_window(ctx, "main", window, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE}) {
            app.frame(app)
            mu.end_window(ctx)
        }
        mu.end(ctx)
        render(&state.picture, ctx, screen, &state.images)
        free_all(context.temp_allocator)
    }
    sc2.close(screen)
    return 0
}
