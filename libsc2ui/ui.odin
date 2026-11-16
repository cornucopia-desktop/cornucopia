// What every fig app links: one sc2 screen, microui laid out in cells, fields for plumer.
// Workstream U in ../ws.md has the plan.
package ui

import fields "../libsc2fields/odin"
import mu "../vendor/microui"
import "sc2"

App :: struct {
    app_id: string,
    frame:  proc(app: ^App),  // the app's widgets, inside the full window; runs each tick
    ctx:    ^mu.Context,
    screen: ^sc2.Screen,
    fields: ^fields.Fields,  // nil when the memfd could not be made
}

// (hole ui-inbox :tags (ui fields) :sev gap) inbox lines are not taken; nothing feeds a cl chain.
// (hole ui-clipboard :tags ui :sev gap) microui's copy and paste reach no clipboard; sc2's is async.
// Returns the exit code.
run :: proc(app: ^App) -> int {
    screen := sc2.open()
    if screen == nil {
        return 1
    }
    copy(screen.app_id[:len(screen.app_id) - 1], app.app_id)  // before the first tick, for window rules
    ctx := new(mu.Context)
    mu.init(ctx)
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
    app.ctx, app.screen, app.fields = ctx, screen, fields.fields_open()

    input: Input
    picture: Picture
    for sc2.tick(screen) != 0 {
        input_feed(&input, ctx, screen, &picture)
        colors_from_palette(ctx, screen)
        mu.begin(ctx)
        window := mu.Rect{0, 0, i32(screen.columns), i32(screen.rows)}
        mu.get_container(ctx, "main").rect = window
        if mu.begin_window(ctx, "main", window, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE}) {
            app.frame(app)
            mu.end_window(ctx)
        }
        mu.end(ctx)
        render(&picture, ctx, screen)
        free_all(context.temp_allocator)
    }
    sc2.close(screen)
    return 0
}
