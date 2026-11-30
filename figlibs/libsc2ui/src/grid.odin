package ui

import mu "../../../vendor/microui"

// Items in rows read left to right, beside a field: the first row next to it, on side. The
// field's own text comes before the first item: the cursor starts there, and there the arrows are
// the field's. The arrow away from the field moves onto the first item; then the arrows move
// between items, and the arrow back from the first row, or escape, returns to the field. A mouse
// move puts the cursor on the item under it, or on the field when it is on none. The cursor shows
// as a button. Enter or a click takes its item; a click is taken, so nothing under or after the
// grid sees it.
Grid :: struct {
    cursor: Maybe(int),  // nil on the field
    scroll: int,  // rows
    side:   Side,
}

// How many columns of column_width fit in width; at least one.
grid_columns :: proc(width, column_width: int) -> int {
    return max(width / max(column_width, 1), 1)
}

// CHANGE when the cursor moved, SUBMIT when its item is taken. column_width holds an item and a
// column of space after it. item gives one item from data.
grid :: proc(app: ^App, grid: ^Grid, count, column_width: int, data: $T, item: proc(app: ^App, data: T, index: int) -> Item) -> (result: mu.Result_Set) {
    ctx := app.ctx
    rect := mu.layout_next(ctx)
    columns := grid_columns(int(rect.w), column_width)
    rows := int(rect.h)
    before := grid.cursor
    if grid_keys(app, grid, count, columns) {
        result += {.SUBMIT}
    }
    if mu.mouse_over(ctx, rect) {
        grid.scroll += int(ctx.scroll_delta.y) / 8 * (grid.side == .Above ? -1 : 1)
        ctx.scroll_delta.y = 0
    }
    under_mouse := item_under_mouse(ctx, grid, rect, count, column_width)
    if mouse_moved(app) {
        grid.cursor = under_mouse  // off the items: back on the field
    }
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, rect) {
        ctx.mouse_pressed_bits = {}
        if index, over := under_mouse.?; over {
            grid.cursor = index
            result += {.SUBMIT}
        }
    }
    if grid.cursor != before {
        result += {.CHANGE}
        if cursor, placed := grid.cursor.?; placed {
            grid.scroll = clamp(grid.scroll, cursor / columns - rows + 1, cursor / columns)
        }
    }
    grid.scroll = clamp(grid.scroll, 0, max((count + columns - 1) / columns - rows, 0))

    state := container_of(ctx, State, "ctx")
    mu.push_clip_rect(ctx, rect)
    for offset in 0 ..< rows {
        y := grid.side == .Above ? rect.y + rect.h - 1 - i32(offset) : rect.y + i32(offset)
        for column in 0 ..< columns {
            index := (grid.scroll + offset) * columns + column
            if index >= count {
                break
            }
            cell := mu.Rect{rect.x + i32(column * column_width), y, i32(column_width - 1), 1}
            cursor, placed := grid.cursor.?
            shade := row_shade(ctx, cell, false, placed && cursor == index)
            item_draw(state, item(app, data, index), cell, ctx.style.colors[.TEXT], shade)
        }
    }
    mu.pop_clip_rect(ctx)
    return
}

// The item the mouse is on, if any.
@(private = "file")
item_under_mouse :: proc(ctx: ^mu.Context, grid: ^Grid, rect: mu.Rect, count, column_width: int) -> Maybe(int) {
    if !mu.mouse_over(ctx, rect) {
        return nil
    }
    columns := grid_columns(int(rect.w), column_width)
    offset := int(ctx.mouse_pos.y - rect.y)
    if grid.side == .Above {
        offset = int(rect.h) - 1 - offset
    }
    across := int(ctx.mouse_pos.x - rect.x)
    index := (grid.scroll + offset) * columns + across / column_width
    if index >= count || across >= columns * column_width {
        return nil
    }
    return index
}

// Whether enter took the cursor's item.
@(private = "file")
grid_keys :: proc(app: ^App, grid: ^Grid, count, columns: int) -> (taken: bool) {
    presses := navigation_presses(app)
    away, back := Navigation.DOWN, Navigation.UP
    if grid.side == .Above {
        away, back = .UP, .DOWN
    }
    cursor, placed := grid.cursor.?
    if !placed {
        if presses[away] > 0 && count > 0 {
            grid.cursor = 0
            navigation_take(app, away)
        }
        return
    }
    if presses[.ESCAPE] > 0 {
        navigation_take(app, .ESCAPE)
        grid.cursor = nil
        return
    }
    if presses[.ENTER] > 0 {
        navigation_take(app, .ENTER)
        return true
    }
    rows := presses[away] - presses[back]
    sideways := presses[.RIGHT] - presses[.LEFT]
    for key in ([]Navigation{away, back, .LEFT, .RIGHT}) {
        navigation_take(app, key)
    }
    if cursor / columns + rows < 0 {
        grid.cursor = nil
        return
    }
    grid.cursor = clamp(cursor + rows * columns + sideways, 0, count - 1)
    return
}
