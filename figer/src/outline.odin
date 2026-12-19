package figer

import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

OUTLINE_INDENT :: 4  // an open item's form, under it

// Items that open in place: under an open one, its form's rows. Several can be open.
Outline :: struct {
    items:    [dynamic]Outline_Item,
    form:     []Control,        // a page bound to each item's record; no text, secret, list or outline
    opened:   map[string]bool,  // by key, so an item stays open through a read and a query
    rows:     [dynamic]Outline_Row,  // outline_rows's
    stale:    bool,                  // items or opened changed since rows was made
    cursor:   int,              // the row, in outline_rows
    scroll:   int,              // eighths of a row
    followed: int,              // the cursor the view last followed
}

Outline_Item :: struct {
    key:    string,  // what names it from one read to the next: a package's name, a device's address
    label:  string,
    record: rawptr,  // what its form edits
    icon:   ui.Icon,
}

Outline_Row :: union {
    Outline_Item_Row,
    Outline_Form_Row,
}

Outline_Item_Row :: struct {
    item: int,
}

Outline_Form_Row :: struct {
    item, control: int,
}

// Draws an outline's rows in height rows and gives the rect they take. Up and down are
// cursor_move's; enter or a click on an item opens or closes it.
outline_draw :: proc(figer: ^Figer, bound: Bound, outline: ^Outline, height: i32, at_cursor: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) -> mu.Rect {
    ctx := figer.ctx
    rows := outline_rows(outline)
    outline.cursor = clamp(outline.cursor, 0, max(len(rows) - 1, 0))
    if outline.cursor != outline.followed {
        outline.followed = outline.cursor
        view := ui.List{cursor = outline.cursor, scroll = outline.scroll}
        ui.list_follow(&view, int(height))
        outline.scroll = view.scroll
    }
    form_labels := i32(0)
    for control in outline.form {
        form_labels = max(form_labels, ctx.text_width(nil, control_label(control)))
    }
    body := mu.get_current_container(ctx).body
    pressed := .LEFT in ctx.mouse_pressed_bits
    top := i32(0)
    for offset in 0 ..< int(height) {
        index := outline.scroll / 8 + offset
        mu.push_id(ctx, uintptr(index))
        defer mu.pop_id(ctx)
        at_row := at_cursor && index == outline.cursor
        row_presses := at_row ? presses : {}
        if index >= len(rows) {
            mu.layout_row(ctx, {-1}, 1)
            mu.layout_next(ctx)
        } else {
            switch row in rows[index] {
            case Outline_Item_Row:
                line := outline_item_draw(figer, outline.items[row.item], outline.opened[outline.items[row.item].key], index == outline.cursor, at_cursor)
                if row_presses[.ENTER] > 0 || (pressed && mu.mouse_over(ctx, line)) {
                    append(events, Pick{bound.name, row.item})
                }
            case Outline_Form_Row:
                control := outline.form[row.control]
                mu.layout_row(ctx, row_widths({OUTLINE_INDENT, form_labels}, control), 1)
                mu.layout_next(ctx)
                label_draw(ctx, control_label(control), at_row)
                taken := len(events)
                control_body_draw(figer, control, outline.items[row.item].record, at_row, row_presses, events)
                for &event in events[taken:] {
                    event = item_event(bound.name, row.item, event)
                }
            }
        }
        line := mu.Rect{body.x, ctx.last_rect.y, body.w, 1}
        if offset == 0 {
            top = line.y
        }
        if pressed && mu.mouse_over(ctx, line) && index < len(rows) && outline_row_takes_cursor(outline, rows[index]) {
            outline.cursor = index
        }
    }
    region := mu.Rect{body.x, top, body.w, height}
    if mu.mouse_over(ctx, region) {
        outline.scroll += int(ctx.scroll_delta.y)
        ctx.scroll_delta.y = 0  // taken here, so the window around does not scroll too
    }
    outline.scroll = clamp(outline.scroll, 0, max(len(rows) - int(height), 0) * 8)
    return region
}

// An item's row: ▸ or ▾, its icon, its label; shaded under the outline's cursor.
@(private = "file")
outline_item_draw :: proc(figer: ^Figer, item: Outline_Item, open, under_cursor, focused: bool) -> mu.Rect {
    ctx := figer.ctx
    mu.layout_row(ctx, {-1}, 1)
    line := mu.layout_next(ctx)
    shade: mu.Color  // none for a plain row
    if under_cursor {
        shade = ctx.style.colors[focused ? .SELECTION_BG : .BASE_HOVER]
        mu.draw_rect(ctx, line, shade)
    }
    mu.draw_control_text(ctx, open ? "▾" : "▸", line, .TEXT)
    text := mu.Rect{line.x + 2, line.y, line.w - 2, 1}
    if item.icon != nil {
        ui.icon(figer, item.icon, {text.x, text.y, ui.ICON_COLUMNS, 1}, ui.color_word(shade))
        text.x += ui.ICON_COLUMNS + 1
        text.w -= ui.ICON_COLUMNS + 1
    }
    mu.draw_control_text(ctx, item.label, text, .TEXT)
    return line
}

// Opens or closes the outline's item at row.
outline_flip :: proc(outline: ^Outline, row: int) {
    key := outline.items[row].key
    stored := key in outline.opened ? key : strings.clone(key)
    outline.opened[stored] = !outline.opened[key]
    outline.stale = true
}

// An outline's rows, top to bottom.
outline_rows :: proc(outline: ^Outline) -> []Outline_Row {
    if !outline.stale {
        return outline.rows[:]
    }
    outline.stale = false
    clear(&outline.rows)
    for item, index in outline.items {
        append(&outline.rows, Outline_Item_Row{index})
        if outline.opened[item.key] {
            for control in 0 ..< len(outline.form) {
                append(&outline.rows, Outline_Form_Row{index, control})
            }
        }
    }
    return outline.rows[:]
}

outline_row_takes_cursor :: proc(outline: ^Outline, row: Outline_Row) -> bool {
    switch row in row {
    case Outline_Item_Row:
        return true
    case Outline_Form_Row:
        return control_takes_cursor(outline.form[row.control])
    }
    return false
}

// Moves the outline's cursor to the next row in direction that takes it; false at its edge.
outline_step :: proc(outline: ^Outline, direction: int) -> bool {
    rows := outline_rows(outline)
    for next := outline.cursor + direction; next >= 0 && next < len(rows); next += direction {
        if outline_row_takes_cursor(outline, rows[next]) {
            outline.cursor = next
            return true
        }
    }
    return false
}

@(private = "file")
item_event :: proc(list: string, row: int, event: Event) -> Event {
    #partial switch inner in event {
    case Change:
        return Item_Change{list, row, inner.name}
    case Press:
        return Item_Press{list, row, inner.name}
    }
    return event
}
