// A text file in a tab: helix's document (../helix) in cells.
package text

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import ui "figlibs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../conf"
import "../grammar"
import "../helix"

Text :: struct {
    path:        string,
    document:    ^helix.Document,
    changed:     bool,  // since the tree last took the text
    top_line:    int,  // the first line shown
    left_cell:   int,  // the first cell shown
    clicked:     time.Tick,
    dragging:    bool,
    fig_forms:   bool,  // judged fig forms when it opened: it cannot be saved while a piece is broken
    highlighter: Maybe(grammar.Highlighter),
}

open :: proc(text: ^Text, path: string) -> os.Error {
    bytes := os.read_entire_file(path, context.allocator) or_return
    defer delete(bytes)
    open_contents(text, path, string(bytes))
    return nil
}

// Shows contents, which no file holds as they are; path names it.
open_contents :: proc(text: ^Text, path, contents: string) {
    text.path = strings.clone(path)
    text.document = helix.open(contents)
}

// The text becomes contents, the caret on the line it was on; undo starts over.
contents_replace :: proc(text: ^Text, contents: string) {
    line := caret_line(text)
    helix.close(text.document)
    text.document = helix.open(contents)
    go_to_line(text, line)
    text.changed = true
}

contents :: proc(text: ^Text, allocator := context.allocator) -> string {
    return helix.text(text.document, allocator)
}

// Where the caret is, how long the text is, and the grammar coloring it. Temp-allocated.
status :: proc(text: ^Text) -> string {
    head := caret(text)
    place := fmt.tprintf("line %d of %d, column %d", head.line + 1, helix.line_count(text.document), head.column + 1)
    if highlighter, has := text.highlighter.?; has {
        return fmt.tprintf("%s  %s", place, highlighter.name)
    }
    return place
}

// Counted from 0.
caret_line :: proc(text: ^Text) -> int {
    return caret(text).line
}

// The primary range's head.
caret :: proc(text: ^Text) -> Position {
    return position_of(text.document, int(primary_range(text).head))
}

@(private = "file")
primary_range :: proc(text: ^Text) -> helix.Range {
    return helix.range(text.document, helix.primary(text.document))
}

close :: proc(text: ^Text) {
    highlight_stop(text)
    helix.close(text.document)
    delete(text.path)
}

// Colored by the grammar from now on.
highlight :: proc(text: ^Text, language: grammar.Language) -> (problem: string, ok: bool) {
    highlighter, open_problem, opened := grammar.highlighter_open(language, contents(text, context.temp_allocator))
    if !opened {
        return open_problem, false
    }
    text.highlighter = highlighter
    text.changed = false
    return "", true
}

highlight_stop :: proc(text: ^Text) {
    if highlighter, has := &text.highlighter.?; has {
        grammar.highlighter_close(highlighter)
    }
    text.highlighter = nil
}

// What it says goes to the status line.
save :: proc(text: ^Text) -> (said: string, ok: bool) {
    bytes := contents(text, context.temp_allocator)
    if text.fig_forms {
        for piece in conf.cut(text.path, bytes, context.temp_allocator) {
            if broken, is_broken := piece.kind.(conf.Broken); is_broken {
                return fmt.tprintf("not saved: %s", broken.problem), false
            }
        }
    }
    if problem := os.write_entire_file(text.path, transmute([]u8)bytes); problem != nil {
        return fmt.tprintf("cannot save %s: %s", text.path, os.error_string(problem)), false
    }
    return fmt.tprintf("saved %s", text.path), true
}

// The selected text; none when nothing is selected. Temp-allocated.
selection :: proc(text: ^Text) -> (selected: string, ok: bool) {
    range := primary_range(text)
    if range.anchor == range.head {
        return
    }
    return helix.selected_text(text.document, context.temp_allocator), true
}

// In place of each selection, or at each caret; one undo step.
selection_replace :: proc(text: ^Text, value: string) {
    edit(text, value)
}

// It takes the keys while it has focus or nothing has, except with alt held: those are
// pearuser's.
draw :: proc(app: ^ui.App, text: ^Text) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    id := mu.get_id(ctx, uintptr(text))
    mu.update_control(ctx, id, area, {.HOLD_FOCUS})
    gutter := i32(len(fmt.tprint(helix.line_count(text.document)))) + 1
    body := mu.Rect{area.x + gutter, area.y, max(area.w - gutter, 1), area.h}
    moved := false
    if (ctx.focus_id == id || ctx.focus_id == 0) && .ALT not_in ctx.key_down_bits {
        moved = keys_take(app, text, int(body.h))
    }
    moved = mouse_take(app, text, body) || moved
    if moved {
        follow(text, int(body.h), int(body.w))
    }
    changes_take(text)
    lines_draw(app, text, area, body, gutter)
}

// value in place of each range, as one undo step.
@(private = "file")
edit :: proc(text: ^Text, value: string) {
    helix.insert(text.document, value)
    helix.commit(text.document)
    text.changed = true
}

// Each range's text, or a caret's up to where motion takes it, as one undo step.
@(private = "file")
delete_to :: proc(text: ^Text, motion: helix.Motion) -> bool {
    deleted := helix.delete(text.document, motion)
    helix.commit(text.document)
    text.changed ||= deleted
    return deleted
}

// Whether the cursors moved or the text changed. Each key acts, whatever came before it. Typing
// joins one undo step until whitespace or any other key.
// (hole text-ops :tags editor :sev gap) the text view's keys are its own layer, not helix's commands as text ops bound in pearuser.conf (decision 32).
@(private = "file")
keys_take :: proc(app: ^ui.App, text: ^Text, rows: int) -> (moved: bool) {
    ctx := app.ctx
    document := text.document
    control := .CTRL in ctx.key_down_bits
    moved = motions_take(app, document, rows)
    if ui.navigation_presses(app)[.ESCAPE] > 0 {
        head := primary_range(text).head
        helix.select(document, int(head), int(head))
    }
    if .BACKSPACE in ctx.key_pressed_bits {
        moved = delete_to(text, control ? .Word_Start_Previous : .Character_Left) || moved
    }
    if .DELETE in ctx.key_pressed_bits {
        moved = delete_to(text, control ? .Word_End_Next : .Character_Right) || moved
    }
    if .RETURN in ctx.key_pressed_bits {
        edit(text, strings.concatenate({helix.line_ending(document), line_indent(helix.line(document, caret_line(text)))}, context.temp_allocator))
        moved = true
    }
    moved = controls_take(app, text) || moved
    if typed := strings.to_string(ctx.text_input); typed != "" && !control {
        helix.insert(document, typed)
        if strings.index_any(typed, " \t\n") >= 0 {
            helix.commit(document)
        }
        text.changed, moved = true, true
    }
    return
}

// helix's motions; shift extends. Control moves by words and paragraphs, and home and end go to
// the text's ends.
@(private = "file")
motions_take :: proc(app: ^ui.App, document: ^helix.Document, rows: int) -> (moved: bool) {
    shift, control := .SHIFT in app.ctx.key_down_bits, .CTRL in app.ctx.key_down_bits
    presses := ui.navigation_presses(app)
    MOVES :: [?]struct {
        key:                  ui.Navigation,
        motion, with_control: helix.Motion,
        count_page:           bool,
    }{
        {.LEFT, .Character_Left, .Word_Start_Previous, false},
        {.RIGHT, .Character_Right, .Word_End_Next, false},
        {.UP, .Line_Up, .Paragraph_Previous, false},
        {.DOWN, .Line_Down, .Paragraph_Next, false},
        {.PAGE_UP, .Line_Up, .Line_Up, true},
        {.PAGE_DOWN, .Line_Down, .Line_Down, true},
        {.HOME, .Line_Start, .Document_Start, false},
        {.END, .Line_End, .Document_End, false},
    }
    for move in MOVES {
        for _ in 0 ..< presses[move.key] {
            helix.commit(document)
            motion := control ? move.with_control : move.motion
            count := move.count_page ? max(rows - 1, 1) : 1
            if shift {
                helix.extend(document, motion, count)
            } else {
                helix.move(document, motion, count)
            }
            moved = true
        }
    }
    return
}

// Tab and the ctrl codes typed: select all, copy, cut, paste, undo, redo.
// (hole text-binds :tags editor :needs text-ops :sev polish) no select line, duplicate line, comment toggle, indent or dedent of a selection, move line.
@(private = "file")
controls_take :: proc(app: ^ui.App, text: ^Text) -> (moved: bool) {
    document := text.document
    for codepoint in ui.text_typed(app) {
        switch codepoint {
        case '\t':
            edit(text, "\t")
            moved = true
        case 0x01:  // ctrl+a
            helix.select_all(document)
            moved = true
        case 0x03:
            ui.clipboard_set(app, copied(text))
        case 0x18:
            if _, selected := selection(text); !selected {
                line_select(text)
            }
            ui.clipboard_set(app, helix.selected_text(document, context.temp_allocator))
            moved = delete_to(text, .Character_Left) || moved
        case 0x16:
            ui.clipboard_request(app)  // its text comes in as typing
        case 0x1a:
            moved = history_step(text, .SHIFT in app.ctx.key_down_bits ? helix.redo : helix.undo) || moved
        case 0x19:
            moved = history_step(text, helix.redo) || moved
        }
    }
    return
}

@(private = "file")
history_step :: proc(text: ^Text, step: proc(document: ^helix.Document) -> bool) -> bool {
    stepped := step(text.document)
    text.changed ||= stepped
    return stepped
}

// The selected text, or with none the caret's line and its line ending. Temp-allocated.
@(private = "file")
copied :: proc(text: ^Text) -> string {
    if selected, ok := selection(text); ok {
        return selected
    }
    return strings.concatenate({helix.line(text.document, caret_line(text)), helix.line_ending(text.document)}, context.temp_allocator)
}

// The caret's line and its line ending, as one range.
@(private = "file")
line_select :: proc(text: ^Text) {
    document := text.document
    line := caret_line(text)
    end := line + 1 < helix.line_count(document) ? helix.line_start(document, line + 1) : helix.char_count(document)
    helix.select(document, helix.line_start(document, line), end)
}

// A click puts the caret, shift+click selects to it, a double click selects a word, a drag
// selects. The wheel scrolls three lines a notch.
@(private = "file")
mouse_take :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) -> (moved: bool) {
    ctx := app.ctx
    document := text.document
    if mu.mouse_over(ctx, body) {
        text.top_line = clamp(text.top_line + int(ctx.scroll_delta.y) * 3 / 8, 0, helix.line_count(document) - 1)
        ctx.scroll_delta.y = 0
    }
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, body) {
        helix.commit(document)
        at := char_under(text, body, ctx.mouse_pos)
        switch {
        case time.tick_since(text.clicked) < ui.DOUBLE_CLICK:
            helix.select_word(document, at)
        case .SHIFT in ctx.key_down_bits:
            helix.select(document, int(primary_range(text).anchor), at)
        case:
            helix.select(document, at, at)
        }
        text.clicked, text.dragging = time.tick_now(), true
        return true
    }
    if text.dragging && .LEFT in ctx.mouse_down_bits && ctx.mouse_delta != {} {
        helix.select(document, int(primary_range(text).anchor), char_under(text, body, ctx.mouse_pos))
        return true
    }
    text.dragging = text.dragging && .LEFT in ctx.mouse_down_bits
    return false
}

@(private = "file")
char_under :: proc(text: ^Text, body: mu.Rect, mouse: mu.Vec2) -> int {
    line := text.top_line + int(mouse.y - body.y)
    cell := max(text.left_cell + int(mouse.x - body.x), 0)
    return char_of(text.document, {line, cell})
}

LINES_ABOVE :: 3  // shown above a line gone to

// One caret at the start of line, counted from 0, with a few lines shown above it.
go_to_line :: proc(text: ^Text, line: int) {
    start := char_of(text.document, {line, 0})
    helix.select(text.document, start, start)
    text.top_line = max(caret_line(text) - LINES_ABOVE, 0)
}

// Scrolls just far enough that the primary caret shows.
@(private = "file")
follow :: proc(text: ^Text, rows, columns: int) {
    head := caret(text)
    text.top_line = clamp(text.top_line, head.line - rows + 1, head.line)
    text.left_cell = clamp(text.left_cell, head.column - columns + 1, head.column)
}

// A range's ends in order, and its head.
@(private = "file")
Shown_Range :: struct {
    start, end, head: Position,
}

@(private = "file")
shown_ranges :: proc(document: ^helix.Document) -> []Shown_Range {
    shown := make([]Shown_Range, helix.range_count(document), context.temp_allocator)
    for &range, index in shown {
        given := helix.range(document, index)
        range = {position_of(document, int(min(given.anchor, given.head))), position_of(document, int(max(given.anchor, given.head))), position_of(document, int(given.head))}
    }
    return shown
}

// Line numbers in the gutter, then each shown line, colored by its grammar, with its selections and
// carets.
@(private = "file")
lines_draw :: proc(app: ^ui.App, text: ^Text, area, body: mu.Rect, gutter: i32) {
    ctx := app.ctx
    document := text.document
    colors := ctx.style.colors
    dim := ui.color(ui.palette(app)[3])
    spans: []grammar.Span
    if highlighter, has := &text.highlighter.?; has {
        spans = grammar.spans(highlighter, text.top_line, text.top_line + int(body.h))
    }
    ranges := shown_ranges(document)
    mu.push_clip_rect(ctx, area)
    defer mu.pop_clip_rect(ctx)
    for row in 0 ..< int(body.h) {
        line := text.top_line + row
        if line >= helix.line_count(document) {
            break
        }
        y := body.y + i32(row)
        mu.draw_text(ctx, nil, fmt.tprintf("%*d", gutter - 1, line + 1), {area.x, y}, dim)
        cells := line_cells(document, line)
        for range in ranges {
            if range.start == range.end || line < range.start.line || line > range.end.line {
                continue
            }
            first := line == range.start.line ? range.start.column : 0
            last := line == range.end.line ? range.end.column : len(cells.runes) + 1  // the line ending shows as a cell
            shown_first := max(first - text.left_cell, 0)
            if shown_last := last - text.left_cell; shown_last > shown_first {
                mu.draw_rect(ctx, {body.x + i32(shown_first), y, i32(shown_last - shown_first), 1}, colors[.SELECTION_BG])
            }
        }
        cell_colors := line_colors(app, cells, line, spans)
        for start := min(text.left_cell, len(cells.runes)); start < len(cells.runes); {
            end := start + 1
            for end < len(cells.runes) && cell_colors[end] == cell_colors[start] {
                end += 1
            }
            run := strings.builder_make(context.temp_allocator)
            for character in cells.runes[start:end] {
                strings.write_rune(&run, character < ' ' ? ' ' : character)
            }
            mu.draw_text(ctx, nil, strings.to_string(run), {body.x + i32(start - text.left_cell), y}, cell_colors[start])
            start = end
        }
        for range in ranges {
            cell := range.head.column
            if range.head.line != line || cell < text.left_cell {
                continue
            }
            at := mu.Rect{body.x + i32(cell - text.left_cell), y, 1, 1}
            mu.draw_rect(ctx, at, colors[.TEXT])
            if cell < len(cells.runes) && cells.runes[cell] >= ' ' {
                mu.draw_text(ctx, nil, fmt.tprint(cells.runes[cell]), {at.x, y}, colors[.WINDOW_BG])
            }
        }
    }
}

// The changed text, into the tree. Taken with no tree too, so it does not stay set.
// (hole syntax-on-helix) the tree is pearuser's, parsed whole again on each change, not helix's Syntax fed the transaction's change set.
@(private = "file")
changes_take :: proc(text: ^Text) {
    defer text.changed = false
    highlighter, has := &text.highlighter.?
    if !has || !text.changed {
        return
    }
    grammar.reparse(highlighter, contents(text, context.temp_allocator))
}

// Each cell's color: text, unless a span paints it. Temp-allocated.
@(private = "file")
line_colors :: proc(app: ^ui.App, cells: Cells, line: int, spans: []grammar.Span) -> []mu.Color {
    cell_colors := make([]mu.Color, len(cells.runes), context.temp_allocator)
    slice.fill(cell_colors, app.ctx.style.colors[.TEXT])
    palette := ui.palette(app)
    for span in spans {
        if line < span.start_line || line > span.end_line {
            continue
        }
        first := line == span.start_line ? cells_column(cells, span.start_column) : 0
        last := line == span.end_line ? cells_column(cells, span.end_column) : len(cells.runes)
        slice.fill(cell_colors[first:last], ui.color(palette[span.slot]))
    }
    return cell_colors
}
