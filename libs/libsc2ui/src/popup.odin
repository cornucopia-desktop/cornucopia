// Boxes above everything else: one at a place, as a dropdown is, and one over the middle of the
// window. And the masked field a secret is typed in.
package ui

import "core:mem"
import shapes "libs:libshapes/src"
import mu "../../../vendor/microui"

// A password as it is typed. secret_forget zeroes it.
Secret :: struct {
    buffer: [256]u8,
    length: int,
}

// Which side of what it hangs from a box lies on; its shadow falls on that side too: half a
// cell, dark, so its edge shows. A cell's column of it falls on the right too.
Side :: enum {
    Below,
    Above,
}

// A panel at rect, its widgets laid out over all of it, its shadow on the row past side and the
// column past its right. They go between this and overlay_end; called each frame it shows.
overlay_begin :: proc(app: ^App, name: string, rect: mu.Rect, side: Side) {
    ctx := app.ctx
    state := container_of(ctx, State, "ctx")
    shade := mu.Rect{rect.x, rect.y + rect.h, rect.w + 1, 1}
    whole := mu.Rect{rect.x, rect.y, rect.w + 1, rect.h + 1}
    if side == .Above {
        shade.y, whole.y = rect.y - 1, rect.y - 1
    }
    container := mu.get_container(ctx, name)
    container.rect, container.open = whole, true
    mu.bring_to_front(ctx, container)
    mu.begin_window(ctx, name, whole, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL, .NO_FRAME})
    colors := ctx.style.colors
    box(state, rect, shapes.panel(color_word(colors[.TITLE_BG]), color_word(colors[.TEXT])))
    shadow(state, shade, side == .Below ? .Shadow_Below : .Shadow_Above)
    mu.draw_rect(ctx, {rect.x + rect.w, rect.y, 1, rect.h}, {0, 0, 0, 255})
    mu.layout_set_next(ctx, rect, false)
    mu.layout_begin_column(ctx)
}

overlay_end :: proc(app: ^App) {
    mu.layout_end_column(app.ctx)
    mu.end_window(app.ctx)
}

// A box over the middle of the window for columns by rows cells of widgets, with a cell of
// margin around them. Its widgets go between this and popup_end; called each frame it shows.
popup_begin :: proc(app: ^App, name: string, columns, rows: i32) {
    width, height := columns + 2, rows + 2
    popup_begin_at(app, name, {(i32(app.screen.columns) - width) / 2, (i32(app.screen.rows) - height) / 2, width, height})
}

// The same box at rect, margin included; its shadow falls past rect's bottom and right.
popup_begin_at :: proc(app: ^App, name: string, rect: mu.Rect) {
    overlay_begin(app, name, rect, .Below)
    mu.layout_set_next(app.ctx, {rect.x + 1, rect.y + 1, max(rect.w - 2, 1), max(rect.h - 2, 1)}, false)
    mu.layout_begin_column(app.ctx)
}

popup_end :: proc(app: ^App) {
    mu.layout_end_column(app.ctx)
    overlay_end(app)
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

// (hole passwords-fixed) exists only to free cloned passwords, with an allocator param; goes once they are ui.Secret values.
// Zeroes text, a copy of a secret's, then frees it.
secret_copy_delete :: proc(text: string, allocator := context.allocator) {
    mem.zero_explicit(raw_data(text), len(text))
    delete(text, allocator)
}
