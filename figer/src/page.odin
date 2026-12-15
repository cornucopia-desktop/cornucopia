// A page: a home's controls, written as forms in NAME.page. build.sh turns them into NAME_page in
// pages.odin, checked at compile time against the home's record (pw.page binds Pw).
package figer

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

// NAME_page. Record ties it to its record's type, so paged takes only that record.
Page :: struct($Record: typeid) {
    controls: []Control,
}

// One form of a page.
Control :: union {
    Bound,
    Level,
    Button,
    Gap,
}

Bound_Kind :: enum {
    Show,     // string
    Cycle,    // Cycle
    Toggle,   // bool
    Text,     // Text
    Secret,   // Text, masked
    List,     // Rows
    Outline,  // Outline
    Arrange,  // Arrangement
}

// A control on one field of the home's record.
Bound :: struct {
    kind:  Bound_Kind,
    name:  string,
    label: string,
    field: uintptr,  // offset in the record
}

// An int field, stepped from 0 to limit.
Level :: struct {
    name:  string,
    label: string,
    field: uintptr,
    step:  int,
    limit: int,
    unit:  string,
}

Button :: struct {
    name:  string,
    label: string,
}

Gap :: struct {}

// Field types in a home's record.
Cycle :: struct {
    choices: [dynamic]string,
    chosen:  int,
}

Text :: struct {
    buffer: [256]u8,
    length: int,
}

text_string :: proc(text: ^Text) -> string {
    return string(text.buffer[:text.length])
}

Rows :: struct {
    items: [dynamic]ui.Item,
    list:  ui.List,
}

Change :: struct {
    name: string,
}

Press :: struct {
    name: string,
}

// Enter on a list's row, or on an outline's item, which opens or closes it.
Pick :: struct {
    name: string,
    row:  int,
}

// A Change in the form under an outline's item row.
Item_Change :: struct {
    list: string,
    row:  int,
    name: string,
}

// A Press in the form under an outline's item row.
Item_Press :: struct {
    list: string,
    row:  int,
    name: string,
}

Event :: union {
    Change,
    Press,
    Pick,
    Item_Change,
    Item_Press,
}

// The page's keys: the row with the cursor, and whether its text field has the typing.
Page_Cursor :: struct {
    row:    int,
    typing: bool,
}

// Draws every control as a row in the area and edits its field in record. Lists and outlines
// share the rows the rest leave.
page_draw :: proc(figer: ^Figer, controls: []Control, record: rawptr) -> []Event {
    ctx := figer.ctx
    cursor := &figer.cursor
    events := make([dynamic]Event, context.temp_allocator)
    cursor_move(figer, controls, record)
    sizes := row_sizes(figer, controls)
    pressed := .LEFT in ctx.mouse_pressed_bits
    typing := cursor.typing
    took_typing := false
    clicked := -1
    for control, index in controls {
        mu.push_id(ctx, uintptr(index))
        defer mu.pop_id(ctx)
        at_cursor := index == cursor.row
        if at_cursor {
            mu.set_focus(ctx, control_focus(ctx, control, record, typing))
        }
        presses := at_cursor && !typing ? ui.navigation_presses(figer) : {}
        row, change := row_draw(figer, control, record, sizes, at_cursor, at_cursor && typing, presses, &events)
        switch change {
        case .Kept:
        case .Began:
            typing, took_typing = true, true
        case .Ended:
            typing = false
        }
        if pressed && mu.mouse_over(ctx, row) && control_takes_cursor(control) {
            clicked = index
        }
        if jump := figer.jump; jump.stage == .Taken && jump.target >= row.y && jump.target < row.y + row.h && control_takes_cursor(control) {
            cursor.row, typing = index, false
            jump_pick(control, record, int(jump.target - row.y), &events)
        }
    }
    // A click moves the cursor to its row; one off every row ends the typing.
    if pressed && clicked != cursor.row {
        typing = took_typing
        if clicked >= 0 {
            cursor.row = clicked
        }
    }
    cursor.typing = typing
    return events[:]
}

@(private = "file")
Row_Sizes :: struct {
    label_columns: i32,  // the widest label; 0 when no control has one
    list_rows:     i32,  // each tall control's share of the rows the rest leave
}

@(private = "file")
row_sizes :: proc(figer: ^Figer, controls: []Control) -> Row_Sizes {
    sizes: Row_Sizes
    tall := 0
    for control in controls {
        sizes.label_columns = max(sizes.label_columns, figer.ctx.text_width(nil, control_label(control)))
        if control_is_tall(control) {
            tall += 1
        }
    }
    sizes.list_rows = i32(max(area_rows(figer) - (len(controls) - tall), 1) / max(tall, 1))
    return sizes
}

// One control's row: its label, then its value; an outline lays out its own rows. typing: the
// row's text field has the typing.
@(private = "file")
row_draw :: proc(figer: ^Figer, control: Control, record: rawptr, sizes: Row_Sizes, at_cursor, typing: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) -> (mu.Rect, Typing_Change) {
    ctx := figer.ctx
    bound, is_bound := control.(Bound)
    if is_bound && bound.kind == .Outline {
        return outline_draw(figer, bound, (^Outline)(rawptr(uintptr(record) + bound.field)), sizes.list_rows, at_cursor, presses, events), .Kept
    }
    body := mu.get_current_container(ctx).body
    height := control_is_tall(control) ? sizes.list_rows : 1
    labelled := sizes.label_columns > 0
    mu.layout_row(ctx, row_widths(labelled ? {sizes.label_columns} : {}, control), height)
    if labelled {
        label_draw(ctx, control_label(control), at_cursor)
    }
    change := Typing_Change.Kept
    if is_bound && (bound.kind == .Text || bound.kind == .Secret) {
        change = text_field_draw(figer, bound, (^Text)(rawptr(uintptr(record) + bound.field)), typing, presses, events)
    } else {
        control_body_draw(figer, control, record, at_cursor, presses, events)
    }
    return {body.x, ctx.last_rect.y, body.w, height}, change
}

// A jump onto a list's or an outline's offset row: as a click on it.
@(private = "file")
jump_pick :: proc(control: Control, record: rawptr, offset: int, events: ^[dynamic]Event) {
    bound, ok := control.(Bound)
    if !ok {
        return
    }
    #partial switch bound.kind {
    case .List:
        rows := (^Rows)(rawptr(uintptr(record) + bound.field))
        if picked := rows.list.scroll / 8 + offset; picked < len(rows.items) {
            rows.list.cursor = picked
            append(events, Pick{bound.name, picked})
        }
    case .Outline:
        outline := (^Outline)(rawptr(uintptr(record) + bound.field))
        rows := outline_rows(outline)
        if picked := outline.scroll / 8 + offset; picked < len(rows) && outline_row_takes_cursor(outline, rows[picked]) {
            outline.cursor = picked
            if item_row, is_item := rows[picked].(Outline_Item_Row); is_item {
                append(events, Pick{bound.name, item_row.item})
            }
        }
    }
}

@(private = "file")
Typing_Change :: enum {
    Kept,
    Began,
    Ended,
}

// A text or secret field: a box, or a textbox while typing. Submit or escape ends the typing; enter
// or a click on the box begins it.
@(private = "file")
text_field_draw :: proc(figer: ^Figer, bound: Bound, text: ^Text, typing: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) -> Typing_Change {
    ctx := figer.ctx
    if typing {
        result := mu.textbox(ctx, text.buffer[:], &text.length, bound.kind == .Secret ? {.MASKED} : {})
        if .CHANGE in result {
            append(events, Change{bound.name})
        }
        if .SUBMIT in result {
            append(events, Press{bound.name})
        }
        if .SUBMIT not_in result && ui.navigation_presses(figer)[.ESCAPE] == 0 {
            return .Kept
        }
        ui.navigation_take(figer, .ENTER)
        ui.navigation_take(figer, .ESCAPE)
        return .Ended
    }
    shown := text_string(text)
    if bound.kind == .Secret {
        shown = strings.repeat("•", utf8.rune_count(shown), context.temp_allocator)
    }
    box := mu.layout_next(ctx)
    ctx.draw_frame(ctx, box, .BASE)
    mu.draw_control_text(ctx, shown, box, .TEXT)
    if presses[.ENTER] > 0 || (.LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, box)) {
        return .Began
    }
    return .Kept
}

// A control's value, right of its label. Text, secret and outline are page_draw's.
control_body_draw :: proc(figer: ^Figer, control: Control, record: rawptr, at_cursor: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) {
    ctx := figer.ctx
    switch control in control {
    case Bound:
        field := rawptr(uintptr(record) + control.field)
        #partial switch control.kind {
        case .List:
            rows := (^Rows)(field)
            if .SUBMIT in ui.list(figer, &rows.list, len(rows.items), rows.items[:], proc(app: ^ui.App, items: []ui.Item, index: int) -> ui.Item {
                return items[index]
            }) {
                append(events, Pick{control.name, rows.list.cursor})
            }
        case .Arrange:
            arrangement_draw(figer, control.name, (^Arrangement)(field), events)
        case .Show:
            mu.label(ctx, (^string)(field)^)
        case .Cycle:
            cycle := (^Cycle)(field)
            count := len(cycle.choices)
            step := presses[.RIGHT] - presses[.LEFT] + presses[.ENTER]
            choice := count > 0 ? cycle.choices[cycle.chosen] : ""
            if .SUBMIT in ui.text_button(figer, strings.concatenate({"‹ ", choice, " ›"}, context.temp_allocator), selected = at_cursor) {
                step += 1
            }
            if step != 0 && count > 0 {
                cycle.chosen = ((cycle.chosen + step) % count + count) % count
                append(events, Change{control.name})
            }
        case .Toggle:
            toggle := (^bool)(field)
            flips := presses[.RIGHT] + presses[.LEFT] + presses[.ENTER]
            if .SUBMIT in ui.text_button(figer, toggle^ ? "on" : "off", lit = toggle^, selected = at_cursor) {
                flips += 1
            }
            if flips % 2 == 1 {
                toggle^ = !toggle^
                append(events, Change{control.name})
            }
        }
    case Level:
        level := (^int)(rawptr(uintptr(record) + control.field))
        change := (presses[.RIGHT] - presses[.LEFT]) * control.step
        if .SUBMIT in ui.glyph_button(figer, '−') {
            change -= control.step
        }
        level_draw(ctx, level^, control.limit, control.unit)
        if .SUBMIT in ui.glyph_button(figer, '+') {
            change += control.step
        }
        if change != 0 {
            level^ = clamp(level^ + change, 0, control.limit)
            append(events, Change{control.name})
        }
    case Button:
        if .SUBMIT in ui.text_button(figer, control.label != "" ? control.label : control.name, selected = at_cursor) || presses[.ENTER] > 0 {
            append(events, Press{control.name})
        }
    case Gap:
    }
}

// lead, then the control's own columns: a level's −, bar and +, else one.
row_widths :: proc(lead: []i32, control: Control) -> []i32 {
    widths := make([dynamic]i32, context.temp_allocator)
    append(&widths, ..lead)
    if _, level := control.(Level); level {
        append(&widths, 2, -3, 2)
    } else {
        append(&widths, -1)
    }
    return widths[:]
}

// Up and down move the cursor between rows that take it; a list takes them itself until its
// edge, and an outline moves its own cursor until its edge.
@(private = "file")
cursor_move :: proc(figer: ^Figer, controls: []Control, record: rawptr) {
    cursor := &figer.cursor
    if len(controls) == 0 {
        return
    }
    cursor.row = clamp(cursor.row, 0, len(controls) - 1)
    if !control_takes_cursor(controls[cursor.row]) {
        next, found := row_next(controls, cursor.row, 1)
        if !found {
            next, _ = row_next(controls, cursor.row, -1)
        }
        cursor.row = next
        cursor.typing = false
    }
    if cursor.typing {
        return
    }
    presses := ui.navigation_presses(figer)
    for key in ([?]ui.Navigation{.UP, .DOWN}) {
        if presses[key] == 0 {
            continue
        }
        direction := key == .DOWN ? 1 : -1
        if bound, ok := controls[cursor.row].(Bound); ok {
            field := rawptr(uintptr(record) + bound.field)
            #partial switch bound.kind {
            case .List:
                rows := (^Rows)(field)
                edge := key == .DOWN ? len(rows.items) - 1 : 0
                if rows.list.cursor != edge && len(rows.items) > 0 {
                    continue
                }
            case .Outline:
                if outline_step((^Outline)(field), direction) {
                    ui.navigation_take(figer, key)
                    continue
                }
            }
        }
        if next, found := row_next(controls, cursor.row, direction); found {
            cursor.row = next
            ui.navigation_take(figer, key)
        }
    }
}

@(private = "file")
row_next :: proc(controls: []Control, row, direction: int) -> (int, bool) {
    for next := row + direction; next >= 0 && next < len(controls); next += direction {
        if control_takes_cursor(controls[next]) {
            return next, true
        }
    }
    return row, false
}

control_takes_cursor :: proc(control: Control) -> bool {
    switch form in control {
    case Bound:
        return form.kind != .Show && form.kind != .Arrange  // an arrangement is the mouse's
    case Level, Button:
        return true
    case Gap:
    }
    return false
}

// A list, an outline or an arrangement: what shares the rows the rest leave.
@(private = "file")
control_is_tall :: proc(control: Control) -> bool {
    bound, ok := control.(Bound)
    return ok && (bound.kind == .List || bound.kind == .Outline || bound.kind == .Arrange)
}

control_label :: proc(control: Control) -> string {
    switch form in control {
    case Bound:
        return form.label
    case Level:
        return form.label
    case Button, Gap:
    }
    return ""
}

// What holds microui's focus while the cursor is on control: a list or a typing text field its
// own, anything else the row, so no list takes the keys.
@(private = "file")
control_focus :: proc(ctx: ^mu.Context, control: Control, record: rawptr, typing: bool) -> mu.Id {
    if bound, ok := control.(Bound); ok {
        field := uintptr(record) + bound.field
        if bound.kind == .List {
            return mu.get_id(ctx, uintptr(&(^Rows)(rawptr(field)).list))
        }
        if typing && (bound.kind == .Text || bound.kind == .Secret) {
            return mu.get_id(ctx, uintptr(&(^Text)(rawptr(field)).buffer[0]))
        }
    }
    return mu.get_id(ctx, "row")
}

label_draw :: proc(ctx: ^mu.Context, label: string, at_cursor: bool) {
    rect := mu.layout_next(ctx)
    if at_cursor {
        mu.draw_rect(ctx, rect, ctx.style.colors[.BASE_HOVER])
    }
    mu.draw_control_text(ctx, label, rect, .TEXT)
}

// A bar of ■ and □ across the rect, then the value and its unit.
@(private = "file")
level_draw :: proc(ctx: ^mu.Context, level, limit: int, unit: string) {
    rect := mu.layout_next(ctx)
    number := fmt.tprint(level, unit, sep = "")
    bar := max(int(rect.w) - len(number) - 1, 0)
    full := bar * level / max(limit, 1)
    shown := strings.concatenate({strings.repeat("■", full, context.temp_allocator), strings.repeat("□", bar - full, context.temp_allocator), " ", number}, context.temp_allocator)
    mu.draw_control_text(ctx, shown, rect, .TEXT)
}
