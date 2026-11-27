// A page: a home's controls, written as forms in NAME.page. build.sh turns them into NAME_page in
// pages.odin, checked at compile time against the home's record (pw.page binds Pw).
package figer

import "core:fmt"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

OUTLINE_INDENT :: 4  // an open item's form, under it
ARRANGEMENT_FILL :: 2.0 / 3  // of the rect, the most the boxes fill; the rest is room to drag into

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

Rows :: struct {
    items: [dynamic]ui.Item,
    list:  ui.List,
}

// Items that open in place: under an open one, its form's rows. Several can be open.
Outline :: struct {
    items:    [dynamic]Outline_Item,
    form:     []Control,  // a page bound to each item's record; no text, secret, list or outline
    cursor:   int,        // the row, in outline_rows
    scroll:   int,        // eighths of a row
    followed: int,        // the cursor the view last followed
}

Outline_Item :: struct {
    label:  string,
    open:   bool,
    record: rawptr,  // what its form edits
    icon:   ui.Icon,
}

// Boxes the user drags with the mouse, each a rect in the home's units, drawn to fit the rows.
// A drop meets the edges of the others in reach, and is a Change.
Arrangement :: struct {
    boxes: [dynamic]Arranged_Box,
    drag:  Maybe(Arrangement_Drag),
}

Arranged_Box :: struct {
    label:    string,
    position: [2]i32,
    size:     [2]i32,
}

// The view is held from the drag's start, so the box moves with the mouse.
Arrangement_Drag :: struct {
    box:     int,
    grabbed: mu.Vec2,  // the mouse's cell then
    start:   [2]i32,   // the box's position then
    view:    Arrangement_View,
}

// The units at the rect's top-left cell, and the units one cell spans across and down.
Arrangement_View :: struct {
    origin: [2]f64,
    cell:   [2]f64,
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

// ui.list hands its row proc only the app, so the list being drawn sits here.
@(private = "file")
drawn_items: []ui.Item

// Draws every control as a row in the area and edits its field in record. Lists and outlines
// share the rows the rest leave.
page_draw :: proc(figer: ^Figer, controls: []Control, record: rawptr) -> []Event {
    ctx := figer.ctx
    cursor := &figer.cursor
    events := make([dynamic]Event, context.temp_allocator)
    cursor_move(figer, controls, record)
    label_columns, lists := i32(0), 0
    for control in controls {
        label_columns = max(label_columns, ctx.text_width(nil, control_label(control)))
        if control_is_tall(control) {
            lists += 1
        }
    }
    list_rows := i32(max(area_rows(figer) - (len(controls) - lists), 1) / max(lists, 1))
    labelled := label_columns > 0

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
        body := mu.get_current_container(ctx).body
        row: mu.Rect
        if bound, ok := control.(Bound); ok && bound.kind == .Outline {
            row = outline_draw(figer, bound, (^Outline)(rawptr(uintptr(record) + bound.field)), list_rows, at_cursor, presses, &events)
        } else {
            height := control_is_tall(control) ? list_rows : 1
            mu.layout_row(ctx, row_widths(labelled ? {label_columns} : {}, control), height)
            if labelled {
                label_draw(ctx, control_label(control), at_cursor)
            }
            #partial switch form in control {
            case Bound:
                field := rawptr(uintptr(record) + form.field)
                #partial switch form.kind {
                case .Text, .Secret:
                    text := (^Text)(field)
                    if at_cursor && typing {
                        result := mu.textbox(ctx, text.buffer[:], &text.length, form.kind == .Secret ? {.MASKED} : {})
                        if .CHANGE in result {
                            append(&events, Change{form.name})
                        }
                        if .SUBMIT in result {
                            append(&events, Press{form.name})
                        }
                        if .SUBMIT in result || ui.navigation_presses(figer)[.ESCAPE] > 0 {
                            typing = false
                            ui.navigation_take(figer, .ENTER)
                            ui.navigation_take(figer, .ESCAPE)
                        }
                    } else {
                        shown := string(text.buffer[:text.length])
                        if form.kind == .Secret {
                            shown = strings.repeat("•", utf8.rune_count(shown), context.temp_allocator)
                        }
                        box := mu.layout_next(ctx)
                        ctx.draw_frame(ctx, box, .BASE)
                        mu.draw_control_text(ctx, shown, box, .TEXT)
                        if presses[.ENTER] > 0 || (pressed && mu.mouse_over(ctx, box)) {
                            typing, took_typing = true, true
                        }
                    }
                case .List:
                    rows := (^Rows)(field)
                    drawn_items = rows.items[:]
                    if .SUBMIT in ui.list(figer, &rows.list, len(rows.items), proc(app: ^ui.App, index: int) -> ui.Item {
                        return drawn_items[index]
                    }) {
                        append(&events, Pick{form.name, rows.list.cursor})
                    }
                case .Arrange:
                    arrangement_draw(figer, form.name, (^Arrangement)(field), &events)
                case:
                    control_body_draw(figer, control, record, at_cursor, presses, &events)
                }
            case:
                control_body_draw(figer, control, record, at_cursor, presses, &events)
            }
            row = {body.x, ctx.last_rect.y, body.w, height}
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

// A one-row control's value, right of its label. Text, secret, list, outline and arrange are page_draw's.
@(private = "file")
control_body_draw :: proc(figer: ^Figer, control: Control, record: rawptr, at_cursor: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) {
    ctx := figer.ctx
    switch control in control {
    case Bound:
        field := rawptr(uintptr(record) + control.field)
        #partial switch control.kind {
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

// Draws an outline's rows in height rows and gives the rect they take. Up and down are
// cursor_move's; enter or a click on an item opens or closes it.
@(private = "file")
outline_draw :: proc(figer: ^Figer, bound: Bound, outline: ^Outline, height: i32, at_cursor: bool, presses: [ui.Navigation]int, events: ^[dynamic]Event) -> mu.Rect {
    ctx := figer.ctx
    rows := outline_rows(outline)
    outline.cursor = clamp(outline.cursor, 0, max(len(rows) - 1, 0))
    if outline.cursor != outline.followed {
        outline.followed = outline.cursor
        if outline.cursor * 8 < outline.scroll {
            outline.scroll = outline.cursor * 8
        }
        if outline.cursor >= outline.scroll / 8 + int(height) {
            outline.scroll = (outline.cursor + 1 - int(height)) * 8
        }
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
                mu.layout_row(ctx, {-1}, 1)
                line := mu.layout_next(ctx)
                shade: mu.Color  // none for a plain row
                if index == outline.cursor {
                    shade = ctx.style.colors[at_cursor ? .SELECTION_BG : .BASE_HOVER]
                    mu.draw_rect(ctx, line, shade)
                }
                item := outline.items[row.item]
                mu.draw_control_text(ctx, item.open ? "▾" : "▸", line, .TEXT)
                text := mu.Rect{line.x + 2, line.y, line.w - 2, 1}
                if item.icon != nil {
                    ui.icon(figer, item.icon, {text.x, text.y, ui.ICON_COLUMNS, 1}, ui.color_word(shade))
                    text.x += ui.ICON_COLUMNS + 1
                    text.w -= ui.ICON_COLUMNS + 1
                }
                mu.draw_control_text(ctx, item.label, text, .TEXT)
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

// Draws the boxes, each in its own accent, the dragged one on top; a press on one drags it.
@(private = "file")
arrangement_draw :: proc(figer: ^Figer, name: string, arrangement: ^Arrangement, events: ^[dynamic]Event) {
    ctx := figer.ctx
    rect := mu.layout_next(ctx)
    view := arrangement_view(figer, arrangement.boxes[:], rect)
    order := make([dynamic]int, context.temp_allocator)
    for index in 0 ..< len(arrangement.boxes) {
        append(&order, index)
    }
    if drag, dragging := arrangement.drag.?; dragging {
        view = drag.view
        box := &arrangement.boxes[drag.box]
        if mu.mouse_over(ctx, rect) {
            moved := ctx.mouse_pos - drag.grabbed
            box.position = drag.start + {i32(math.round(f64(moved.x) * view.cell.x)), i32(math.round(f64(moved.y) * view.cell.y))}
        }
        if .LEFT not_in ctx.mouse_down_bits {
            arrangement_snap(arrangement.boxes[:], drag.box, max(view.cell.x, view.cell.y))
            arrangement.drag = nil
            if box.position != drag.start {
                append(events, Change{name})
            }
        }
        ordered_remove(&order, drag.box)
        append(&order, drag.box)
    } else if .LEFT in ctx.mouse_pressed_bits {
        #reverse for index in order {
            if mu.mouse_over(ctx, arrangement_rect(view, arrangement.boxes[index], rect)) {
                arrangement.drag = Arrangement_Drag{index, ctx.mouse_pos, arrangement.boxes[index].position, view}
                break
            }
        }
    }
    ink := ui.palette(figer)[0]
    for index in order {
        box := arrangement.boxes[index]
        shown := arrangement_rect(view, box, rect)
        ui.button_draw(figer, shown, ui.accent(figer, index, len(arrangement.boxes) - 1), ink)
        label := ui.label_cut(box.label, int(shown.w))
        mu.draw_text(ctx, nil, label, {shown.x + (shown.w - ctx.text_width(nil, label)) / 2, shown.y + (shown.h - 1) / 2}, ui.color(ink))
    }
}

// Fits every box in ARRANGEMENT_FILL of rect, centred, true to its shape in pixels.
@(private = "file")
arrangement_view :: proc(figer: ^Figer, boxes: []Arranged_Box, rect: mu.Rect) -> Arrangement_View {
    if len(boxes) == 0 {
        return {cell = {1, 1}}
    }
    low, high := [2]f64{math.F64_MAX, math.F64_MAX}, [2]f64{-math.F64_MAX, -math.F64_MAX}
    for box in boxes {
        low = {min(low.x, f64(box.position.x)), min(low.y, f64(box.position.y))}
        high = {max(high.x, f64(box.position.x + box.size.x)), max(high.y, f64(box.position.y + box.size.y))}
    }
    pixel := [2]f64{f64(max(figer.screen.cell_width, 1)), f64(max(figer.screen.cell_height, 1))}
    cells := [2]f64{f64(rect.w), f64(rect.h)}
    span := (high - low) / (cells * pixel * ARRANGEMENT_FILL)
    cell := max(span.x, span.y, 1) * pixel
    return {origin = (low + high - cells * cell) / 2, cell = cell}
}

// The cells box takes in rect; at least one, so a small box still shows.
@(private = "file")
arrangement_rect :: proc(view: Arrangement_View, box: Arranged_Box, rect: mu.Rect) -> mu.Rect {
    cell :: proc(view: Arrangement_View, units: [2]i32) -> [2]i32 {
        shown := ([2]f64{f64(units.x), f64(units.y)} - view.origin) / view.cell
        return {i32(math.round(shown.x)), i32(math.round(shown.y))}
    }
    top_left, bottom_right := cell(view, box.position), cell(view, box.position + box.size)
    return {rect.x + top_left.x, rect.y + top_left.y, max(bottom_right.x - top_left.x, 1), max(bottom_right.y - top_left.y, 1)}
}

// Moves the box at moved, on each axis, so its nearest edge within reach meets an edge of another.
@(private = "file")
arrangement_snap :: proc(boxes: []Arranged_Box, moved: int, reach: f64) {
    box := &boxes[moved]
    for axis in 0 ..< 2 {
        nearest, shift := reach, i32(0)
        for other, index in boxes {
            if index == moved {
                continue
            }
            low, high := other.position[axis], other.position[axis] + other.size[axis]
            for wanted in ([4]i32{low, high, low - box.size[axis], high - box.size[axis]}) {
                if distance := abs(f64(wanted - box.position[axis])); distance < nearest {
                    nearest, shift = distance, wanted - box.position[axis]
                }
            }
        }
        box.position[axis] += shift
    }
}

// Opens or closes the outline's item at row, and keeps that in opened by key, so it outlives a read
// and a query.
outline_flip :: proc(outline: ^Outline, row: int, opened: ^map[string]bool, key: string) {
    open := !opened[key]
    stored := key in opened ? key : strings.clone(key)
    opened[stored] = open
    outline.items[row].open = open
}

// An outline's rows, top to bottom, until the frame's end.
outline_rows :: proc(outline: ^Outline) -> []Outline_Row {
    rows := make([dynamic]Outline_Row, context.temp_allocator)
    for item, index in outline.items {
        append(&rows, Outline_Item_Row{index})
        if item.open {
            for control in 0 ..< len(outline.form) {
                append(&rows, Outline_Form_Row{index, control})
            }
        }
    }
    return rows[:]
}

@(private = "file")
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
@(private = "file")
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

// lead, then the control's own columns: a level's −, bar and +, else one.
@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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
