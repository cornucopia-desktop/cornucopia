// What every cornucopia app links: one sc2 screen, microui laid out in cells, and fields if asked for.
// Workstream U in ../ws.md has the plan.
package ui

import "core:strings"
import "core:sync"
import fields "libs:libsc2fields/src"
import forms "../../../vendor/forms/libforms/src"
import mu "../../../vendor/microui"
import "sc2"

App :: struct {
    app_id:   string,
    title:    Maybe(string),  // the window's, else sc2 shows the program's name
    parent:   Maybe(string),  // an xdg-foreign v2 handle of the window this one is a child of
    surface:  Surface,              // where sc2 shows the app; the zero value is a window
    frame:    proc(app: ^App),  // the app's widgets, inside the full window; runs each tick
    config_path: string,        // the config it reads, under the config home: "currant/currant.conf", "cornucopia/global.conf"
    config:   proc(app: ^App, file: ^forms.File),  // that file, at each load; nil to read only the look
    config_built_in: string,                      // that file as shipped, written to the config home when it is missing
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
    drag:      Drag,
    ending:    Ending,
}

// How run ends. Ended by the host, it goes back to sc2's prompt.
Ending :: enum {
    RUNNING,
    CLOSING,     // quit: the window closes
    HANDED_OFF,  // hand_off: sc2 runs the next program in the window
}

// A contract text field: text, cut to fit, ending in a 0.
text_put :: proc(field: []u8, text: string) {
    length := copy(field[:len(field) - 1], text)
    field[length] = 0
}

// Ends run after this tick, and the window with it.
quit :: proc(app: ^App) {
    container_of(app.ctx, State, "ctx").ending = .CLOSING
}

// Ends run after this tick; sc2 then runs command, the program first, in the app's window. false
// when command is empty or does not fit sc2's exit_command, and run goes on.
hand_off :: proc(app: ^App, command: []string) -> bool {
    words := make([]cstring, len(command) + 1, context.temp_allocator)
    for word, index in command {
        words[index] = strings.clone_to_cstring(word, context.temp_allocator)
    }
    if len(command) == 0 || sc2.hand_off(app.screen, raw_data(words)) == 0 {
        return false
    }
    container_of(app.ctx, State, "ctx").ending = .HANDED_OFF
    return true
}

// In place of run, for an app with nothing to show: its window closes before it ever shows.
close_unshown :: proc(app: ^App) {
    if screen := sc2.open(); screen != nil {
        surface_ask(screen, app)
        sc2.close_window(screen)
        sc2.close(screen)
    }
}

// Before the first tick: the first commit places the surface, and window rules match the app_id.
@(private = "file")
surface_ask :: proc(screen: ^sc2.Screen, app: ^App) {
    text_put(screen.app_id[:], app.app_id)
    if title, titled := app.title.?; titled {
        text_put(screen.title[:], title)
    }
    if parent, has_parent := app.parent.?; has_parent {
        text_put(screen.parent[:], parent)
    }
    screen.surface_kind, screen.surface_position = app.surface.kind, app.surface.position
    screen.surface_columns, screen.surface_rows = app.surface.columns, app.surface.rows
}

// Held for all but sc2's wait, so in a process of many windows one draws at a time.
@(private = "file")
frame_lock: sync.Mutex

// Returns the exit code.
run :: proc(app: ^App) -> int {
    return run_screen(app, sc2.open())
}

// run on a screen opened from fds handed over; one thread for each window.
run_screen :: proc(app: ^App, screen: ^sc2.Screen) -> int {
    if screen == nil {
        return 1
    }
    sync.lock(&frame_lock)
    surface_ask(screen, app)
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
    wake_add(screen)
    if app.uses_fields {
        // (hole fields-per-process :tags ui :sev gap) libsc2fields change: one fields memfd per process, found by pid, with one static wake; a second window cannot have its own.
        app.fields = fields.fields_open(wake)
    }
    theme_open(&state.theme, app)
    clipboard_open(state)

    for state.ending == .RUNNING {
        sync.unlock(&frame_lock)
        ticked := sc2.tick(screen) != 0
        sync.lock(&frame_lock)
        if !ticked {
            break
        }
        input_feed(&state.input, ctx, screen, &state.picture)
        clipboard_feed(state)
        theme_take(&state.theme)
        images_begin(&state.images, app)
        colors_from_palette(ctx, palette(app))
        mu.begin(ctx)
        window := mu.Rect{0, 0, i32(screen.columns), i32(screen.rows)}
        mu.get_container(ctx, "main").rect = window
        if mu.begin_window(ctx, "main", window, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE}) {
            app.frame(app)
            mu.end_window(ctx)
        }
        drag_publish(state)
        mu.end(ctx)
        render(&state.picture, ctx, screen, &state.images)
        free_all(context.temp_allocator)
    }
    if state.ending == .CLOSING {
        sc2.close_window(screen)
    }
    wake_remove(screen)
    sc2.close(screen)
    state_free(state)
    app.ctx, app.screen = nil, nil
    sync.unlock(&frame_lock)
    return 0
}

@(private = "file")
state_free :: proc(state: ^State) {
    images_free(&state.images)
    theme_close(&state.theme)
    delete(state.input.typed)
    delete(state.picture.layers)
    delete(state.picture.styles)
    delete(state.clipboard.pasting)
    free(state)
}
