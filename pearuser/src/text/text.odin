// A text file in a tab: slopd's editing core (document.odin, undo.odin) in cells.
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

Text :: struct {
    path:        string,
    document:    Document,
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
    text.path = strings.clone(path)
    document_init(&text.document)
    document_set_text(&text.document, string(bytes))
    return nil
}

// Shows contents, which no file holds as they are; path names it.
open_contents :: proc(text: ^Text, path, contents: string) {
    text.path = strings.clone(path)
    document_init(&text.document)
    document_set_text(&text.document, contents)
}

// The text becomes contents, the caret on the line it was on; undo starts over.
contents_replace :: proc(text: ^Text, contents: string) {
    line := caret_line(text)
    document_set_text(&text.document, contents)
    document_reset_cursor(&text.document, {line, 0})
}

// Where the caret is, how long the text is, and the grammar coloring it. Temp-allocated.
status :: proc(text: ^Text) -> string {
    document := &text.document
    head := document.cursors[document.primary].head
    place := fmt.tprintf("line %d of %d, column %d", head.line + 1, document_line_count(document), document_cell_column(document, head) + 1)
    if highlighter, has := text.highlighter.?; has {
        return fmt.tprintf("%s  %s", place, highlighter.name)
    }
    return place
}

// Counted from 0.
caret_line :: proc(text: ^Text) -> int {
    return text.document.cursors[text.document.primary].head.line
}

close :: proc(text: ^Text) {
    highlight_stop(text)
    document_destroy(&text.document)
    delete(text.path)
}

// Colored by the grammar from now on.
highlight :: proc(text: ^Text, name: string) -> (problem: string, ok: bool) {
    highlighter, open_problem, opened := grammar.highlighter_open(name, document_string(&text.document, context.temp_allocator))
    if !opened {
        return open_problem, false
    }
    text.highlighter = highlighter
    clear(&text.document.changes)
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
    bytes := document_string(&text.document, context.temp_allocator)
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

// The main cursor's selection; none when nothing is selected. Temp-allocated.
selection :: proc(text: ^Text) -> (selected: string, ok: bool) {
    cursor := text.document.cursors[text.document.primary]
    if !cursor_has_selection(cursor) {
        return
    }
    start, end := cursor_range(cursor)
    return document_text(&text.document, start, end, context.temp_allocator), true
}

// In place of each selection, or at each caret.
selection_replace :: proc(text: ^Text, value: string) {
    document_insert(&text.document, value)
}

// It takes the keys while it has focus or nothing has, except with alt held: those are
// pearuser's.
draw :: proc(app: ^ui.App, text: ^Text) {
    ctx := app.ctx
    document := &text.document
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    id := mu.get_id(ctx, uintptr(text))
    mu.update_control(ctx, id, area, {.HOLD_FOCUS})
    gutter := i32(len(fmt.tprint(document_line_count(document)))) + 1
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

// Whether the cursors moved or the text changed. Each key acts, whatever came before it.
// (hole text-ops :tags editor :needs text-on-helix :sev gap) the text view's keys are its own layer, not helix's commands as text ops bound in pearuser.conf (decision 32).
@(private = "file")
keys_take :: proc(app: ^ui.App, text: ^Text, rows: int) -> (moved: bool) {
    ctx := app.ctx
    document := &text.document
    control := .CTRL in ctx.key_down_bits
    moved = motions_take(app, document, rows)
    if ui.navigation_presses(app)[.ESCAPE] > 0 {
        document_set_head(document, document.cursors[document.primary].head, false)
    }
    if .BACKSPACE in ctx.key_pressed_bits {
        moved = (control ? document_delete_word_back(document) : document_backspace(document)) || moved
    }
    if .DELETE in ctx.key_pressed_bits {
        moved = (control ? document_delete_word_forward(document) : document_delete(document)) || moved
    }
    if .RETURN in ctx.key_pressed_bits {
        line := document_line(document, document.cursors[document.primary].head.line)
        moved = document_insert(document, strings.concatenate({"\n", string(line[:line_indent_columns(line)])}, context.temp_allocator)) || moved
    }
    moved = controls_take(app, text) || moved
    if typed := strings.to_string(ctx.text_input); typed != "" && !control {
        moved = document_insert(document, typed) || moved
    }
    return
}

// (hole text-on-helix) keys move by slopd's motions, not helix-core's movement.
@(private = "file")
motions_take :: proc(app: ^ui.App, document: ^Document, rows: int) -> (moved: bool) {
    shift, control := .SHIFT in app.ctx.key_down_bits, .CTRL in app.ctx.key_down_bits
    presses := ui.navigation_presses(app)
    MOVES :: [?]struct {
        key:              ui.Navigation,
        motion, with_control: Motion,
        count_page:       bool,
    }{
        {.LEFT, .Left, .Word_Left, false},
        {.RIGHT, .Right, .Word_Right, false},
        {.UP, .Up, .Paragraph_Up, false},
        {.DOWN, .Down, .Paragraph_Down, false},
        {.PAGE_UP, .Up, .Up, true},
        {.PAGE_DOWN, .Down, .Down, true},
        {.HOME, .Home, .Document_Start, false},
        {.END, .End, .Document_End, false},
    }
    for move in MOVES {
        for _ in 0 ..< presses[move.key] {
            document_move(document, control ? move.with_control : move.motion, shift, move.count_page ? max(rows - 1, 1) : 1)
            moved = true
        }
    }
    return
}

// Tab and the ctrl codes typed: select all, copy, cut, paste, undo, redo.
// (hole text-binds :tags editor :needs text-ops :sev polish) no select line, duplicate line, comment toggle, indent or dedent of a selection, move line.
@(private = "file")
controls_take :: proc(app: ^ui.App, text: ^Text) -> (moved: bool) {
    document := &text.document
    for codepoint in ui.text_typed(app) {
        switch codepoint {
        case '\t':
            moved = document_insert(document, "\t") || moved
        case 0x01:  // ctrl+a
            document_select_all(document)
            moved = true
        case 0x03:
            ui.clipboard_set(app, document_copy(document, context.temp_allocator))
        case 0x18:
            ui.clipboard_set(app, document_copy(document, context.temp_allocator))
            moved = document_cut(document) || moved
        case 0x16:
            ui.clipboard_request(app)  // its text comes in as typing
        case 0x1a:
            moved = (.SHIFT in app.ctx.key_down_bits ? document_redo(document) : document_undo(document)) || moved
        case 0x19:
            moved = document_redo(document) || moved
        }
    }
    return
}

// A click puts the caret, shift+click selects to it, a double click selects a word, a drag
// selects. The wheel scrolls three lines a notch.
@(private = "file")
mouse_take :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) -> (moved: bool) {
    ctx := app.ctx
    document := &text.document
    if mu.mouse_over(ctx, body) {
        text.top_line = clamp(text.top_line + int(ctx.scroll_delta.y) * 3 / 8, 0, document_line_count(document) - 1)
        ctx.scroll_delta.y = 0
    }
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, body) {
        position := position_under(text, body, ctx.mouse_pos)
        if time.tick_since(text.clicked) < ui.DOUBLE_CLICK {
            document_select_word(document, position)
        } else {
            document_set_head(document, position, .SHIFT in ctx.key_down_bits)
        }
        text.clicked, text.dragging = time.tick_now(), true
        return true
    }
    if text.dragging && .LEFT in ctx.mouse_down_bits && ctx.mouse_delta != {} {
        document_set_head(document, position_under(text, body, ctx.mouse_pos), true)
        return true
    }
    text.dragging = text.dragging && .LEFT in ctx.mouse_down_bits
    return false
}

@(private = "file")
position_under :: proc(text: ^Text, body: mu.Rect, mouse: mu.Vec2) -> Position {
    document := &text.document
    line := clamp(text.top_line + int(mouse.y - body.y), 0, document_line_count(document) - 1)
    cell := max(text.left_cell + int(mouse.x - body.x), 0)
    return document_clamp(document, {line, document_byte_column(document, line, cell)})
}

LINES_ABOVE :: 3  // shown above a line gone to

// One caret at the start of line, counted from 0, with a few lines shown above it.
go_to_line :: proc(text: ^Text, line: int) {
    document_reset_cursor(&text.document, {line, 0})
    text.top_line = max(text.document.cursors[0].head.line - LINES_ABOVE, 0)
}

// Scrolls just far enough that the primary caret shows.
@(private = "file")
follow :: proc(text: ^Text, rows, columns: int) {
    head := text.document.cursors[text.document.primary].head
    text.top_line = clamp(text.top_line, head.line - rows + 1, head.line)
    cell := document_cell_column(&text.document, head)
    text.left_cell = clamp(text.left_cell, cell - columns + 1, cell)
}

// Line numbers in the gutter, then each shown line, colored by its grammar, with its selections and
// carets.
@(private = "file")
lines_draw :: proc(app: ^ui.App, text: ^Text, area, body: mu.Rect, gutter: i32) {
    ctx := app.ctx
    document := &text.document
    colors := ctx.style.colors
    dim := ui.color(ui.palette(app)[3])
    spans: []grammar.Span
    if highlighter, has := &text.highlighter.?; has {
        spans = grammar.spans(highlighter, text.top_line, text.top_line + int(body.h))
    }
    mu.push_clip_rect(ctx, area)
    defer mu.pop_clip_rect(ctx)
    for row in 0 ..< int(body.h) {
        line := text.top_line + row
        if line >= document_line_count(document) {
            break
        }
        y := body.y + i32(row)
        mu.draw_text(ctx, nil, fmt.tprintf("%*d", gutter - 1, line + 1), {area.x, y}, dim)
        cells := document_cells(document, line)
        for cursor in document.cursors {
            start, end := cursor_range(cursor)
            if !cursor_has_selection(cursor) || line < start.line || line > end.line {
                continue
            }
            first := line == start.line ? cells_column(cells, start.column) : 0
            last := line == end.line ? cells_column(cells, end.column) : len(cells.runes) + 1  // the newline shows as a cell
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
        for cursor in document.cursors {
            if cursor.head.line != line {
                continue
            }
            cell := cells_column(cells, cursor.head.column)
            if cell < text.left_cell {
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

// The document's splices, into the tree. Taken with no tree too, so they do not pile up.
// (hole syntax-on-helix) the tree is pearuser's, fed slopd's splices, not helix's Syntax fed the transaction's change set.
@(private = "file")
changes_take :: proc(text: ^Text) {
    document := &text.document
    defer clear(&document.changes)
    highlighter, has := &text.highlighter.?
    if !has || len(document.changes) == 0 {
        return
    }
    splices := make([]grammar.Splice, len(document.changes), context.temp_allocator)
    for change, index in document.changes {
        splices[index] = {
            change.start, change.old_end, change.new_end,
            {change.start_position.line, change.start_position.column},
            {change.old_end_position.line, change.old_end_position.column},
            {change.new_end_position.line, change.new_end_position.column},
        }
    }
    grammar.reparse(highlighter, document_string(document, context.temp_allocator), splices)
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
