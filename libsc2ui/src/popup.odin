// A box over the middle of the window, above everything else, and the masked field a secret is
// typed in.
package ui

import "core:mem"
import mu "../../vendor/microui"

// A password as it is typed. secret_forget zeroes it.
Secret :: struct {
    buffer: [256]u8,
    length: int,
}

// A box for columns by rows cells of widgets, with a cell of margin around them. Its widgets go
// between this and popup_end; called each frame it shows.
popup_begin :: proc(app: ^App, name: string, columns, rows: i32) {
    ctx := app.ctx
    width, height := columns + 2, rows + 2
    rect := mu.Rect{(i32(app.screen.columns) - width) / 2, (i32(app.screen.rows) - height) / 2, width, height}
    container := mu.get_container(ctx, name)
    container.rect, container.open = rect, true
    mu.bring_to_front(ctx, container)
    mu.begin_window(ctx, name, rect, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL})
    mu.draw_rect(ctx, rect, ctx.style.colors[.TITLE_BG])
    mu.layout_set_next(ctx, {rect.x + 1, rect.y + 1, columns, rows}, false)
    mu.layout_begin_column(ctx)
}

popup_end :: proc(app: ^App) {
    mu.layout_end_column(app.ctx)
    mu.end_window(app.ctx)
}

// The masked field, focused while it shows. True when enter is pressed in it, which it takes.
secret_field :: proc(app: ^App, secret: ^Secret) -> bool {
    ctx := app.ctx
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&secret.buffer[0])))
    if .SUBMIT not_in mu.textbox(ctx, secret.buffer[:], &secret.length, {.MASKED}) {
        return false
    }
    navigation_take(app, .ENTER)
    return true
}

secret_text :: proc(secret: ^Secret) -> string {
    return string(secret.buffer[:secret.length])
}

secret_forget :: proc(secret: ^Secret) {
    mem.zero_explicit(&secret.buffer, len(secret.buffer))
    secret.length = 0
}
