// What every fig app links: one sc2 screen, microui laid out in cells, and fields if asked for.
// Workstream U in ../ws.md has the plan.
package ui

import fields "figlibs:libsc2fields/src"
import forms "figlibs:libforms/src"
import mu "../../../vendor/microui"
import "sc2"

App :: struct {
    app_id:   string,
    surface:  Surface,              // where sc2host shows the app; the zero value is a window
    frame:    proc(app: ^App),  // the app's widgets, inside the full window; runs each tick
    config_path: string,        // the config it reads, under the config home: "figshell/figshell.conf", "fig/global.conf"
    config:   proc(app: ^App, file: ^forms.File),  // that file, at each load; nil to read only the look
    config_built_in: string,                      // that file as shipped, written to the config home when it is missing
    font:     string,           // the font file glyph images use; empty for sc2's default
    uses_fields: bool,          // opens the fields memfd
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
    zoom:      int,  // ZOOM_STEPs from the config's cell size
    quitting:  bool,
}

ZOOM_STEP :: 2  // pixels of cell height
ZOOM_SMALLEST :: 6
ZOOM_LARGEST :: 200

// A contract text field: text, cut to fit, ending in a 0.
text_put :: proc(field: []u8, text: string) {
    length := copy(field[:len(field) - 1], text)
    field[length] = 0
}

// Cells grow by steps, or shrink when steps is negative, inside ZOOM_SMALLEST and ZOOM_LARGEST.
zoom :: proc(app: ^App, steps: int) {
    state := container_of(app.ctx, State, "ctx")
    base := zoom_base(state)
    state.zoom = (clamp(base + (state.zoom + steps) * ZOOM_STEP, ZOOM_SMALLEST, ZOOM_LARGEST) - base) / ZOOM_STEP
}

// Back to the config's cell size.
zoom_reset :: proc(app: ^App) {
    container_of(app.ctx, State, "ctx").zoom = 0
}

// The config's cell size; the host's when the config gives none.
@(private = "file")
zoom_base :: proc(state: ^State) -> int {
    return state.theme.size != 0 ? int(state.theme.size) : int(state.app.screen.host_font_size)
}

// Ends run after this tick.
quit :: proc(app: ^App) {
    container_of(app.ctx, State, "ctx").quitting = true
}

// Returns the exit code.
run :: proc(app: ^App) -> int {
    screen := sc2.open()
    if screen == nil {
        return 1
    }
    text_put(screen.app_id[:], app.app_id)  // before the first tick, for window rules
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
    theme_open(&state.theme, app)
    clipboard_open(state)

    for !state.quitting && sc2.tick(screen) != 0 {
        input_feed(&state.input, ctx, screen, &state.picture)
        clipboard_feed(state)
        theme_take(&state.theme)
        screen.font_size = state.zoom == 0 ? state.theme.size : u16(zoom_base(state) + state.zoom * ZOOM_STEP)
        text_put(screen.font_path[:], state.theme.font)
        text_put(screen.scheme_path[:], state.theme.scheme)
        images_begin(&state.images, app)
        colors_from_palette(ctx, palette(app))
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
