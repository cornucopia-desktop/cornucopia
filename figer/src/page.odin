// A page: a home's controls, written as forms in NAME.page. build.sh turns them into NAME_page in
// pages.odin, checked at compile time against the home's record (pw.page binds Pw).
package figer

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import ui "../../libsc2ui/src"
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
    Show,    // string
    Cycle,   // Cycle
    Toggle,  // bool
    Text,    // Text
    Secret,  // Text, masked
    List,    // Rows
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

Change :: struct {
    name: string,
}

Press :: struct {
    name: string,
}

Pick :: struct {
    name: string,
    row:  int,
}

Event :: union {
    Change,
    Press,
    Pick,
}

// The page's keys: the row with the cursor, and whether its text field has the typing.
Page_Cursor :: struct {
    row:    int,
    typing: bool,
}

// ui.list hands its row proc only the app, so the list being drawn sits here.
@(private = "file")
drawn_items: []ui.Item

// Draws every control as a row in the area and edits its field in record. Lists share the rows
// the rest leave.
page_draw :: proc(figer: ^Figer, controls: []Control, record: rawptr) -> []Event {
    ctx := figer.ctx
    cursor := &figer.cursor
    events := make([dynamic]Event, context.temp_allocator)
    cursor_move(figer, controls, record)
    label_columns, lists := i32(0), 0
    for control in controls {
        label_columns = max(label_columns, ctx.text_width(nil, control_label(control)))
        if bound, ok := control.(Bound); ok && bound.kind == .List {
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
        height := i32(1)
        widths := labelled ? []i32{label_columns, -1} : []i32{-1}
        #partial switch control in control {
        case Bound:
            if control.kind == .List {
                height = list_rows
            }
        case Level:
            widths = labelled ? []i32{label_columns, 2, -3, 2} : []i32{2, -3, 2}
        }
        mu.layout_row(ctx, widths, height)
        if at_cursor {
            mu.set_focus(ctx, control_focus(ctx, control, record, typing))
        }
        if labelled {
            label_draw(ctx, control_label(control), at_cursor)
        }
        presses := at_cursor && !typing ? ui.navigation_presses(figer) : {}
        switch control in control {
        case Bound:
            field := rawptr(uintptr(record) + control.field)
            switch control.kind {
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
                    append(&events, Change{control.name})
                }
            case .Toggle:
                toggle := (^bool)(field)
                flips := presses[.RIGHT] + presses[.LEFT] + presses[.ENTER]
                if .SUBMIT in ui.text_button(figer, toggle^ ? "on" : "off", lit = toggle^, selected = at_cursor) {
                    flips += 1
                }
                if flips % 2 == 1 {
                    toggle^ = !toggle^
                    append(&events, Change{control.name})
                }
            case .Text, .Secret:
                text := (^Text)(field)
                if at_cursor && typing {
                    // (hole secret-mask :tags figer :sev gap) a secret shows plain while it has the typing; libsc2ui needs a masked textbox.
                    result := mu.textbox(ctx, text.buffer[:], &text.length)
                    if .CHANGE in result {
                        append(&events, Change{control.name})
                    }
                    if .SUBMIT in result || ui.navigation_presses(figer)[.ESCAPE] > 0 {
                        typing = false
                        ui.navigation_take(figer, .ENTER)
                        ui.navigation_take(figer, .ESCAPE)
                    }
                } else {
                    shown := string(text.buffer[:text.length])
                    if control.kind == .Secret {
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
                    append(&events, Pick{control.name, rows.list.cursor})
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
                append(&events, Change{control.name})
            }
        case Button:
            if .SUBMIT in ui.text_button(figer, control.label != "" ? control.label : control.name, selected = at_cursor) ||
               presses[.ENTER] > 0 {
                append(&events, Press{control.name})
            }
        case Gap:
        }
        row := mu.Rect{mu.get_current_container(ctx).body.x, ctx.last_rect.y, mu.get_current_container(ctx).body.w, height}
        if pressed && mu.mouse_over(ctx, row) && control_takes_cursor(control) {
            clicked = index
        }
        if jump := figer.jump; jump.stage == .Taken && jump.target >= row.y && jump.target < row.y + row.h && control_takes_cursor(control) {
            cursor.row, typing = index, false
            if bound, ok := control.(Bound); ok && bound.kind == .List {
                rows := (^Rows)(rawptr(uintptr(record) + bound.field))
                if picked := rows.list.scroll / 8 + int(jump.target - row.y); picked < len(rows.items) {
                    rows.list.cursor = picked
                    append(&events, Pick{bound.name, picked})
                }
            }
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

// Up and down move the cursor between rows that take it; a list takes them itself until its edge.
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
        if bound, ok := controls[cursor.row].(Bound); ok && bound.kind == .List {
            rows := (^Rows)(rawptr(uintptr(record) + bound.field))
            edge := key == .DOWN ? len(rows.items) - 1 : 0
            if rows.list.cursor != edge && len(rows.items) > 0 {
                continue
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
        return form.kind != .Show
    case Level, Button:
        return true
    case Gap:
    }
    return false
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
