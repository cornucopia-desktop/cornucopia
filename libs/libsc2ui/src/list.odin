package ui

import "core:slice"
import "core:time"
import mu "../../../vendor/microui"

// A list the keyboard and the mouse drive: one cursor, only the rows in view built, scrolled by
// eighths of a cell in its own layer. Its shape lays its items out as rows, or as a grid of
// square tiles, where a row is one item and a selection is the same in both. The cursor goes to
// the row the mouse moves onto; up, down and the pages move it, and in a grid left and right;
// home and end jump. Return or a double click opens its row. It shows as a button
// while the list takes the keys or the mouse is on it. A list that selects: space selects at the
// cursor, a click selects its row alone, ctrl+click adds or takes away one, a right drag selects
// the rows it crosses, escape clears. A click on a selected row keeps the selection, for a left
// drag to carry, which drag_paths_offer gives sc2 while held; letting go without a drag selects
// that row alone. Selected rows are a flat
// shade, a line's with a mark at the left in a base16 accent; neighbours differ. Its fixed rows, the
// first, are never selected; a click on one clears the selection. A double right click on a row
// is right_doubled's that frame.
List :: struct {
    shape:         List_Shape,
    cursor:        int,
    follows:       bool,  // put by list_cursor_put: scrolled to when next drawn
    scroll:        int,  // eighths of a cell
    selected:      [dynamic]bool,
    selects:       bool,
    fixed_rows:    int,
    keys:          List_Keys,
    sizes:         bool,  // as lines, each item's size before its icon
    clicked:       Click,
    right_clicked: Click,
    right_doubled: Maybe(int),  // the row a double right click was on, this frame
    right_drag:    Maybe(Right_Drag),  // while the right button is held
    pressed_on:    Maybe(int),  // a selected row pressed, which is selected alone if let go there
    held:          bool,  // the left button went down on a row and is still down
    body:          mu.Rect,  // its rows, where last drawn
    resting_until: time.Tick,  // it takes no clicks before then
}

List_Shape :: enum {
    Lines,  // a row each, its whole width
    Grid,   // tiles left to right, as many a row as fit
}

TILE_COLUMNS :: 10  // with TILE_ROWS, about square: a cell is about twice as tall as wide
TILE_ROWS :: 5

// Where a body puts its items: columns of slots, each slot's width and height in cells, a gap of
// cells at its right and bottom.
@(private = "file")
Slots :: struct {
    columns:       int,
    width, height: int,
    gap:           int,
}

@(private = "file")
slots_of :: proc(shape: List_Shape, body: mu.Rect) -> Slots {
    switch shape {
    case .Lines:
        return {1, int(body.w), 1, 0}
    case .Grid:
        return {grid_columns(int(body.w) + 1, TILE_COLUMNS + 1), TILE_COLUMNS + 1, TILE_ROWS + 1, 1}  // the last column needs no gap
    }
    unreachable()
}

// Cells tall that count items take; the last row needs no gap.
@(private = "file")
slots_height :: proc(slots: Slots, count: int) -> int {
    return max((count + slots.columns - 1) / slots.columns * slots.height - slots.gap, 0)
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

// Puts the cursor on index, scrolled to when the list is next drawn.
list_cursor_put :: proc(list: ^List, index: int) {
    list.cursor, list.follows = index, true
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
    slots := slots_of(list.shape, body)
    if slots_height(slots, count) > rows {
        body.w -= 1  // the scrollbar's column
        slots = slots_of(list.shape, body)
    }
    content := slots_height(slots, count)
    before := list.cursor

    focused := list_focused(app, list)
    if focused {
        page := max(rows / slots.height - 1, 1) * slots.columns
        list.cursor += (presses[.DOWN] - presses[.UP]) * slots.columns + (presses[.PAGE_DOWN] - presses[.PAGE_UP]) * page
        if list.shape == .Grid {
            list.cursor += presses[.RIGHT] - presses[.LEFT]
            navigation_take(app, .LEFT)
            navigation_take(app, .RIGHT)
        }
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
    }
    if list.cursor != before || list.follows {
        slots_follow(list, slots, rows)
        list.follows = false
    }
    if mu.mouse_over(ctx, rect) {
        list.scroll += int(ctx.scroll_delta.y)
        ctx.scroll_delta.y = 0  // taken here, so the window around does not scroll too
    }
    list.scroll = clamp(list.scroll, 0, max(content - rows, 0) * 8)
    if index, on_row := row_under_mouse(app, list, count, body); on_row && mouse_moved(app) && index != list.cursor {
        list.cursor = index
        result += {.CHANGE}
    }

    list.body = body
    list_draw(app, list, count, data, row, body, focused || list.keys == .Never || mu.mouse_over(ctx, body))
    if content > rows {
        bar := mu.Rect{rect.x + rect.w - 1, rect.y, 1, rect.h}
        ctx.draw_frame(ctx, bar, .SCROLL_BASE)
        thumb := max(rows * rows / content, 1)
        top := (list.scroll / 8) * (rows - thumb) / max(content - rows, 1)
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
    return row_in(list, count, body, app.ctx.mouse_pos)
}

// The row at a cell, where the list was last drawn.
list_row_at :: proc(list: ^List, count: int, place: mu.Vec2) -> (index: int, on_row: bool) {
    body := list.body
    if place.x < body.x || place.x >= body.x + body.w || place.y < body.y || place.y >= body.y + body.h {
        return
    }
    return row_in(list, count, body, place)
}

// The row at place, a cell inside body; none in a gap.
@(private = "file")
row_in :: proc(list: ^List, count: int, body: mu.Rect, place: mu.Vec2) -> (index: int, on_row: bool) {
    slots := slots_of(list.shape, body)
    across, down := int(place.x - body.x), list.scroll / 8 + int(place.y - body.y)
    if across / slots.width >= slots.columns || across % slots.width >= slots.width - slots.gap || down % slots.height >= slots.height - slots.gap {
        return
    }
    index = down / slots.height * slots.columns + across / slots.width
    return index, index < count
}

// Scrolls a list of lines just far enough that the cursor's row shows whole.
list_follow :: proc(list: ^List, rows: int) {
    slots_follow(list, {columns = 1, height = 1, gap = 0}, rows)
}

@(private = "file")
slots_follow :: proc(list: ^List, slots: Slots, rows: int) {
    top := list.cursor / slots.columns * slots.height
    if top * 8 < list.scroll {
        list.scroll = top * 8
    }
    bottom := top + slots.height - slots.gap
    if bottom * 8 > list.scroll + rows * 8 {
        list.scroll = (bottom - rows) * 8
    }
}

list_draw :: proc(app: ^App, list: ^List, count: int, data: $T, row: proc(app: ^App, data: T, index: int) -> Item, body: mu.Rect, cursor_shown: bool) {
    ctx := app.ctx
    state := container_of(ctx, State, "ctx")
    colors := ctx.style.colors
    slots := slots_of(list.shape, body)
    top, eighths := list.scroll / 8, list.scroll % 8
    layer := mu.push_command(ctx, mu.Command_Layer)
    layer.rect, layer.scroll = body, {0, i32(eighths)}
    clip := body
    if eighths != 0 {
        clip.h += 1  // the row that shows in part
    }
    mu.push_clip_rect(ctx, clip)
    palette := palette(app)
    accents := MARK_ACCENTS
    slot_rows: for slot_row in top / slots.height ..= (top + int(clip.h) - 1) / slots.height {
        for column in 0 ..< slots.columns {
            index := slot_row * slots.columns + column
            if index >= count {
                break slot_rows
            }
            slot := mu.Rect{body.x + i32(column * slots.width), body.y + i32(slot_row * slots.height - top), i32(slots.width - slots.gap), i32(slots.height - slots.gap)}
            shade := row_shade(ctx, slot, list.selected[index], cursor_shown && index == list.cursor)
            switch list.shape {
            case .Lines:
                if list.selected[index] {
                    mu.draw_rect(ctx, {slot.x, slot.y, 1, 1}, color(palette[accents[index % len(accents)]]))
                }
                shown := row(app, data, index)
                line := mu.Rect{slot.x + 1, slot.y, slot.w - 1, 1}
                if list.sizes && line.w > SIZE_COLUMNS {
                    if bytes, has_size := shown.size.?; has_size {
                        mu.draw_text(ctx, ctx.style.font, size_text(bytes), {line.x, line.y}, color(palette[4]))
                    }
                    line.x += SIZE_COLUMNS + 1
                    line.w -= SIZE_COLUMNS + 1
                }
                item_draw(state, shown, line, colors[.TEXT], shade)
            case .Grid:
                tile_draw(state, row(app, data, index), slot, colors[.TEXT], shade)
            }
        }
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
