package ui

import "core:slice"
import "core:time"
import mu "../../../vendor/microui"

// A list the keyboard and the mouse drive: one cursor, only the rows in view built, scrolled by
// eighths in its own layer. The cursor goes to the row the mouse moves onto; up, down and the
// pages move it, home and end jump. Return or a double click opens its row. It shows as a button
// while the list takes the keys or the mouse is on it. A list that selects: space selects at the
// cursor, a click selects its row alone, ctrl+click adds or takes away one, a right drag selects
// the rows it crosses, escape clears. A click on a selected row keeps the selection, for a left
// drag to carry, which drag_paths_offer gives sc2 while held; letting go without a drag selects
// that row alone. Selected rows are a flat
// shade, with a mark at the left in a base16 accent; neighbours differ. Its fixed rows, the
// first, are never selected; a click on one clears the selection. A double right click on a row
// is right_doubled's that frame.
List :: struct {
    cursor:        int,
    scroll:        int,  // eighths of a row
    selected:      [dynamic]bool,
    selects:       bool,
    fixed_rows:    int,
    keys:          List_Keys,
    clicked:       Click,
    right_clicked: Click,
    right_doubled: Maybe(int),  // the row a double right click was on, this frame
    right_drag:    Maybe(Right_Drag),  // while the right button is held
    pressed_on:    Maybe(int),  // a selected row pressed, which is selected alone if let go there
    held:          bool,  // the left button went down on a row and is still down
    body:          mu.Rect,  // its rows, where last drawn
    resting_until: time.Tick,  // it takes no clicks before then
}

// A right drag selects from its row once it leaves it, so a right click alone selects nothing.
Right_Drag :: struct {
    from:  int,
    moved: bool,
}

// The last click with a button, for a second on the same row.
Click :: struct {
    tick: time.Tick,
    row:  int,
}

DOUBLE_CLICK :: 400 * time.Millisecond
REST :: DOUBLE_CLICK  // after list_rest

// Its rows were replaced under the mouse, as when a folder is gone into: for a moment it takes no
// clicks, so one meant for the old rows never lands on the new. A press or drag on the old rows
// ends.
list_rest :: proc(list: ^List) {
    list.resting_until = time.tick_add(time.tick_now(), REST)
    list.pressed_on, list.held, list.right_drag = nil, false, nil
}

// base08 to base0E, 3 apart around the color wheel each row: as far as 7 hues allow.
MARK_ACCENTS :: [7]int{0x8, 0xB, 0xE, 0xA, 0xD, 0x9, 0xC}

// When a list takes the keys.
List_Keys :: enum {
    Unfocused_Too,  // while it has focus, or nothing has
    Focused,
    Never,  // its owner moves the cursor, which always shows: a popup's list under its query
}

// Whether it takes the keys this frame.
list_focused :: proc(app: ^App, list: ^List) -> bool {
    focus := app.ctx.focus_id
    switch list.keys {
    case .Unfocused_Too:
        return focus == 0 || focus == mu.get_id(app.ctx, uintptr(list))
    case .Focused:
        return focus == mu.get_id(app.ctx, uintptr(list))
    case .Never:
    }
    return false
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
    if focused && list.selects && presses[.SPACE] > 0 && count > 0 && list.cursor >= list.fixed_rows {
        list.selected[list.cursor] = !list.selected[list.cursor]
        result += {.CHANGE}
    }
    if focused && list.selects && presses[.ESCAPE] > 0 && slice.contains(list.selected[:], true) {
        slice.fill(list.selected[:], false)
        navigation_take(app, .ESCAPE)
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
    if index, on_row := row_under_mouse(app, list, count, body); on_row && mouse_moved(app) && index != list.cursor {
        list.cursor = index
        result += {.CHANGE}
    }

    list.body = body
    list_draw(app, list, count, data, row, body, focused || list.keys == .Never || mu.mouse_over(ctx, body))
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
    list.right_doubled = nil
    if .RIGHT not_in ctx.mouse_down_bits {
        list.right_drag = nil
    }
    if .LEFT not_in ctx.mouse_down_bits {
        list.held = false
    }
    index, on_row := row_under_mouse(app, list, count, body)
    if pressed, held := list.pressed_on.?; held && .LEFT not_in ctx.mouse_down_bits {
        list.pressed_on = nil
        if on_row && index == pressed && pressed < len(list.selected) && !drag_running(app) {
            slice.fill(list.selected[:], false)
            list.selected[pressed] = true
            result += {.CHANGE}
        }
    }
    if !on_row || time.tick_diff(time.tick_now(), list.resting_until) > 0 {
        return
    }
    if .RIGHT in ctx.mouse_pressed_bits && ctx.focus_id == id {
        if click_again(&list.right_clicked, index) {
            list.right_doubled = index
        }
        if list.selects && index >= list.fixed_rows {
            list.right_drag = Right_Drag{from = index}
        }
    }
    if .LEFT in ctx.mouse_pressed_bits && ctx.focus_id == id {
        if click_again(&list.clicked, index) {
            result += {.SUBMIT}
        }
        list.cursor = index
        list.held = true
        if !list.selects {
            return result + {.CHANGE}
        }
        switch {
        case index < list.fixed_rows:
            if .CTRL not_in ctx.key_down_bits {
                slice.fill(list.selected[:], false)
            }
        case .CTRL in ctx.key_down_bits:
            list.selected[index] = !list.selected[index]
        case list.selected[index]:
            list.pressed_on = index
        case:
            slice.fill(list.selected[:], false)
            list.selected[index] = true
        }
        return result + {.CHANGE}
    }
    if drag, dragging := &list.right_drag.?; dragging && (drag.moved || index != drag.from) {
        drag.moved = true
        slice.fill(list.selected[:], false)
        slice.fill(list.selected[max(min(drag.from, index), list.fixed_rows):min(max(drag.from, index), count - 1) + 1], true)  // a read again may have shortened it
        if index != list.cursor {
            list.cursor = index
            result += {.CHANGE}
        }
    }
    return
}

// Whether this click on row is the second within DOUBLE_CLICK; a third starts again.
@(private = "file")
click_again :: proc(click: ^Click, row: int) -> bool {
    again := click.row == row && time.tick_since(click.tick) < DOUBLE_CLICK
    click^ = again ? {} : {time.tick_now(), row}
    return again
}

@(private = "file")
row_under_mouse :: proc(app: ^App, list: ^List, count: int, body: mu.Rect) -> (index: int, on_row: bool) {
    if !mu.mouse_over(app.ctx, body) {
        return
    }
    index = list.scroll / 8 + int(app.ctx.mouse_pos.y - body.y)
    return index, index < count
}

// The row at a cell, where the list was last drawn.
list_row_at :: proc(list: ^List, count: int, place: mu.Vec2) -> (index: int, on_row: bool) {
    body := list.body
    if place.x < body.x || place.x >= body.x + body.w || place.y < body.y || place.y >= body.y + body.h {
        return
    }
    index = list.scroll / 8 + int(place.y - body.y)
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

list_draw :: proc(app: ^App, list: ^List, count: int, data: $T, row: proc(app: ^App, data: T, index: int) -> Item, body: mu.Rect, cursor_shown: bool) {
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
    palette := palette(app)
    accents := MARK_ACCENTS
    for offset in 0 ..< int(clip.h) {
        index := list.scroll / 8 + offset
        if index >= count {
            break
        }
        line := mu.Rect{body.x, body.y + i32(offset), body.w, 1}
        shade := row_shade(ctx, line, list.selected[index], cursor_shown && index == list.cursor)
        if list.selected[index] {
            mu.draw_rect(ctx, {line.x, line.y, 1, 1}, color(palette[accents[index % len(accents)]]))
        }
        item_draw(container_of(ctx, State, "ctx"), row(app, data, index), {line.x + 1, line.y, line.w - 1, 1}, colors[.TEXT], shade)
    }
    mu.pop_clip_rect(ctx)
    mu.push_command(ctx, mu.Command_Layer_End)
}

// A row or an item's shade under rect, given back for its icon: a selected one flat, the cursor's
// a button over that. 0 for a plain one.
row_shade :: proc(ctx: ^mu.Context, rect: mu.Rect, selected, at_cursor: bool) -> (shade: u32) {
    if selected {
        ctx.draw_frame(ctx, rect, .SELECTION_BG)
        shade = color_word(ctx.style.colors[.SELECTION_BG])
    }
    if at_cursor {
        ctx.draw_frame(ctx, rect, .BUTTON_HOVER)
        shade = color_word(ctx.style.colors[.BUTTON_HOVER])
    }
    return
}
