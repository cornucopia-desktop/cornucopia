package ui

import "core:slice"
import "core:time"
import mu "../../../vendor/microui"

// A list the keyboard drives: a cursor, a selection, only the rows in view built, scrolled by
// eighths in its own layer. It takes the keys when it has focus, or when nothing else has.
// Up, down and the pages move; home and end jump; space selects; return opens. A click selects
// its row alone, ctrl+click adds or takes away one, a drag selects the rows it crosses. The cursor
// shows while the keys drive (input_mode); the row under the mouse while the mouse does.
List :: struct {
    cursor:       int,
    scroll:       int,  // eighths of a row
    selected:     [dynamic]bool,
    clicked:      time.Tick,  // the last click, for a double click on the cursor row
    focus_only:   bool,  // it takes the keys only while it has focus, not when nothing has
    dragged_from: Maybe(int),  // the row a drag selects from, while the button is held
}

DOUBLE_CLICK :: 400 * time.Millisecond

// Whether it takes the keys this frame.
list_focused :: proc(app: ^App, list: ^List) -> bool {
    focus := app.ctx.focus_id
    return focus == mu.get_id(app.ctx, uintptr(list)) || (focus == 0 && !list.focus_only)
}

// SUBMIT on return or a double click on the cursor row; CHANGE when the cursor or the selection
// moved. row gives one row's item from data.
list :: proc(app: ^App, list: ^List, count: int, data: $T, row: proc(app: ^App, data: T, index: int) -> Item) -> (result: mu.Result_Set) {
    ctx := app.ctx
    presses := container_of(ctx, State, "ctx").input.presses
    id := mu.get_id(ctx, uintptr(list))
    rect := mu.layout_next(ctx)
    mu.update_control(ctx, id, rect, {.HOLD_FOCUS})
    resize(&list.selected, count)
    rows := int(rect.h)
    body := rect
    if count > rows {
        body.w -= 1  // the scrollbar's column
    }
    before := list.cursor

    focused := list_focused(app, list)
    if focused {
        page := max(rows - 1, 1)
        list.cursor += presses[.DOWN] - presses[.UP] + (presses[.PAGE_DOWN] - presses[.PAGE_UP]) * page
        if presses[.HOME] > 0 {
            list.cursor = 0
        }
        if presses[.END] > 0 {
            list.cursor = count - 1
        }
    }
    list.cursor = clamp(list.cursor, 0, max(count - 1, 0))
    result += list_mouse_take(app, list, count, body, id)
    if focused && presses[.SPACE] > 0 && count > 0 {
        list.selected[list.cursor] = !list.selected[list.cursor]
        result += {.CHANGE}
    }
    if focused && presses[.ENTER] > 0 && count > 0 {
        result += {.SUBMIT}
    }
    if list.cursor != before {
        result += {.CHANGE}
        list_follow(list, rows)
    }
    if mu.mouse_over(ctx, rect) {
        list.scroll += int(ctx.scroll_delta.y)
        ctx.scroll_delta.y = 0  // taken here, so the window around does not scroll too
    }
    list.scroll = clamp(list.scroll, 0, max(count - rows, 0) * 8)

    list_draw(app, list, count, data, row, body, focused)
    if count > rows {
        bar := mu.Rect{rect.x + rect.w - 1, rect.y, 1, rect.h}
        ctx.draw_frame(ctx, bar, .SCROLL_BASE)
        thumb := max(rows * rows / count, 1)
        top := (list.scroll / 8) * (rows - thumb) / max(count - rows, 1)
        ctx.draw_frame(ctx, {bar.x, bar.y + i32(top), 1, i32(thumb)}, .SCROLL_THUMB)
    }
    return
}

// A click, ctrl+click or drag on a row.
@(private = "file")
list_mouse_take :: proc(app: ^App, list: ^List, count: int, body: mu.Rect, id: mu.Id) -> (result: mu.Result_Set) {
    ctx := app.ctx
    if .LEFT not_in ctx.mouse_down_bits {
        list.dragged_from = nil
    }
    index, on_row := row_under_mouse(app, list, count, body)
    if !on_row {
        return
    }
    if .LEFT in ctx.mouse_pressed_bits && ctx.focus_id == id {
        if index == list.cursor && time.tick_since(list.clicked) < DOUBLE_CLICK {
            result += {.SUBMIT}
        }
        list.cursor, list.clicked = index, time.tick_now()
        if .CTRL in ctx.key_down_bits {
            list.selected[index] = !list.selected[index]
        } else {
            slice.fill(list.selected[:], false)
            list.selected[index] = true
            list.dragged_from = index
        }
        return result + {.CHANGE}
    }
    if from, dragging := list.dragged_from.?; dragging && index != list.cursor {
        slice.fill(list.selected[:], false)
        slice.fill(list.selected[min(from, index):min(max(from, index), count - 1) + 1], true)  // a read again may have shortened it
        list.cursor = index
    }
    return
}

@(private = "file")
row_under_mouse :: proc(app: ^App, list: ^List, count: int, body: mu.Rect) -> (index: int, on_row: bool) {
    if !mu.mouse_over(app.ctx, body) {
        return
    }
    index = list.scroll / 8 + int(app.ctx.mouse_pos.y - body.y)
    return index, index < count
}

// Scrolls just far enough that the cursor's row shows whole.
list_follow :: proc(list: ^List, rows: int) {
    if list.cursor * 8 < list.scroll {
        list.scroll = list.cursor * 8
    }
    if (list.cursor + 1) * 8 > list.scroll + rows * 8 {
        list.scroll = (list.cursor + 1 - rows) * 8
    }
}

list_draw :: proc(app: ^App, list: ^List, count: int, data: $T, row: proc(app: ^App, data: T, index: int) -> Item, body: mu.Rect, focused: bool) {
    ctx := app.ctx
    colors := ctx.style.colors
    eighths := list.scroll % 8
    layer := mu.push_command(ctx, mu.Command_Layer)
    layer.rect, layer.scroll = body, {0, i32(eighths)}
    clip := body
    if eighths != 0 {
        clip.h += 1  // the row that shows in part
    }
    mu.push_clip_rect(ctx, clip)
    keyboard := input_mode(app) == .Keyboard
    hovered, hovering := row_under_mouse(app, list, count, body)
    palette := palette(app)
    for offset in 0 ..< int(clip.h) {
        index := list.scroll / 8 + offset
        if index >= count {
            break
        }
        line := mu.Rect{body.x, body.y + i32(offset), body.w, 1}
        shade: mu.Color  // none for a plain row
        switch {
        case keyboard && index == list.cursor:
            shade = colors[focused ? .SELECTION_BG : .BASE_HOVER]
        case !keyboard && hovering && index == hovered:
            shade = colors[.BASE_HOVER]
        case list.selected[index]:
            shade = colors[.BUTTON]
        }
        if shade.a != 0 {
            mu.draw_rect(ctx, line, shade)
        }
        if list.selected[index] {
            mu.draw_rect(ctx, {line.x, line.y, 1, 1}, color(palette[0x8 + index % 7]))  // neighbours differ
        }
        item_draw(container_of(ctx, State, "ctx"), row(app, data, index), {line.x + 1, line.y, line.w - 1, 1}, colors[.TEXT], color_word(shade))
    }
    mu.pop_clip_rect(ctx)
    mu.push_command(ctx, mu.Command_Layer_End)
}
