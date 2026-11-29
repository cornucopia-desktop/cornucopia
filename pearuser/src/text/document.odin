package text

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// slopd's editing core: a piece table and its cursors. A Position is a line and a byte column;
// the cell grid drawn is a different thing, and cells and document_cell_column are the bridge.
// document_clamp is the one gate that keeps a column on a rune boundary.
//
// Held: at least one line, at least one cursor, cursors sorted by head and not overlapping.
// primary is the cursor the view follows; after an edit it is the topmost.
// (hole text-on-helix :tags editor :needs helix-text-ffi :sev gap) the document is slopd's piece table, cursors and undo, not helix-core's rope, selection and history.
Document :: struct {
    table:   Piece_Table,
    cursors: [dynamic]Cursor,
    primary: int,
    undo:    Undo,
    changes: [dynamic]Change,  // since the text tab last took them
}

Position :: struct {
    line:   int,
    column: int,  // bytes into the line
}

// anchor == head is no selection; head is the moving end. goal is the column kept through up and
// down, in cells.
Cursor :: struct {
    anchor, head: Position,
    goal:         int,
}

// One splice, in the order made: [start, old_end) became [start, new_end), with their positions
// as they were then.
Change :: struct {
    start, old_end, new_end:                            int,
    start_position, old_end_position, new_end_position: Position,
}

// The bytes in [start, end) become text. caret_shift moves the caret left of the text's end, in
// bytes on that line: 1 lands inside a new pair.
Edit :: struct {
    start, end:  int,
    text:        string,
    caret_shift: int,
}

Motion :: enum {
    Left,
    Right,
    Word_Left,
    Word_Right,
    Home,
    End,
    Document_Start,
    Document_End,
    Up,
    Down,
    Paragraph_Up,  // to the blank line before the paragraph, as emacs's backward-paragraph
    Paragraph_Down,
}

document_init :: proc(document: ^Document) {
    table_init(&document.table)
    append(&document.cursors, Cursor{})
}

document_destroy :: proc(document: ^Document) {
    table_destroy(&document.table)
    delete(document.cursors)
    delete(document.changes)
    undo_destroy(document)
}

// Replaces everything, one cursor at the start, no undo. CRLF becomes LF and one trailing
// newline is dropped; a save puts it back.
document_set_text :: proc(document: ^Document, text: string) {
    undo_destroy(document)
    table_load(&document.table, normalize(text))
    document_reset_cursor(document, {})
}

// With the trailing newline the load dropped.
document_string :: proc(document: ^Document, allocator := context.allocator) -> string {
    text := table_read(&document.table, 0, document.table.size, context.temp_allocator)
    return strings.concatenate({string(text), "\n"}, allocator)
}

document_reset_cursor :: proc(document: ^Document, position: Position) {
    clamped := document_clamp(document, position)
    clear(&document.cursors)
    append(&document.cursors, Cursor{clamped, clamped, document_cell_column(document, clamped)})
    document.primary = 0
}

document_line_count :: proc(document: ^Document) -> int {
    return table_line_count(&document.table)
}

document_line_length :: proc(document: ^Document, line: int) -> int {
    return table_line_length(&document.table, line)
}

// Without the newline. Dead after the next edit.
document_line :: proc(document: ^Document, line: int, allocator := context.temp_allocator) -> []u8 {
    return table_line(&document.table, line, allocator)
}

document_offset :: proc(document: ^Document, position: Position) -> int {
    clamped := document_clamp(document, position)
    return document.table.line_starts[clamped.line] + clamped.column
}

document_position :: proc(document: ^Document, offset: int) -> Position {
    clamped := clamp(offset, 0, document.table.size)
    line := table_line_at(&document.table, clamped)
    return {line, clamped - document.table.line_starts[line]}
}

cursor_has_selection :: proc(cursor: Cursor) -> bool {
    return cursor.anchor != cursor.head
}

cursor_range :: proc(cursor: Cursor) -> (start, end: Position) {
    if position_less(cursor.head, cursor.anchor) {
        return cursor.head, cursor.anchor
    }
    return cursor.anchor, cursor.head
}

position_less :: proc(first, second: Position) -> bool {
    return first.line < second.line || (first.line == second.line && first.column < second.column)
}

// One cell per rune. offsets has one more entry than runes, the line's byte length, so a cell
// range needs no case at the end. Temp-allocated.
Cells :: struct {
    runes:   []rune,
    offsets: []int,
}

document_cells :: proc(document: ^Document, line: int) -> Cells {
    source := document_line(document, line)
    runes := make([dynamic]rune, 0, len(source), context.temp_allocator)
    offsets := make([dynamic]int, 0, len(source) + 1, context.temp_allocator)
    for index := 0; index < len(source); {
        character, size := utf8.decode_rune(source[index:])
        append(&runes, character)
        append(&offsets, index)
        index += max(size, 1)
    }
    append(&offsets, len(source))
    return {runes[:], offsets[:]}
}

// The cell a byte column sits at, rounded up onto a rune.
cells_column :: proc(cells: Cells, byte_column: int) -> int {
    low, high := 0, len(cells.offsets)
    for low < high {
        middle := (low + high) / 2
        if cells.offsets[middle] < byte_column {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return min(low, len(cells.runes))
}

document_cell_column :: proc(document: ^Document, position: Position) -> int {
    source := document_line(document, position.line)
    count := 0
    for index := 0; index < min(position.column, len(source)); count += 1 {
        _, size := utf8.decode_rune(source[index:])
        index += max(size, 1)
    }
    return count
}

document_byte_column :: proc(document: ^Document, line, cell: int) -> int {
    source := document_line(document, line)
    index, count := 0, 0
    for index < len(source) && count < cell {
        _, size := utf8.decode_rune(source[index:])
        index += max(size, 1)
        count += 1
    }
    return index
}

// Onto a real line, a real column and a rune boundary.
document_clamp :: proc(document: ^Document, position: Position) -> Position {
    line := clamp(position.line, 0, document_line_count(document) - 1)
    source := document_line(document, line)
    column := clamp(position.column, 0, len(source))
    for column > 0 && column < len(source) && source[column] & 0xC0 == 0x80 {
        column -= 1
    }
    return {line, column}
}

// A click: select keeps the anchor, as shift does.
document_set_head :: proc(document: ^Document, position: Position, select: bool) {
    clamped := document_clamp(document, position)
    cursor := &document.cursors[document.primary]
    cursor_place(cursor, clamped, select)
    cursor.goal = document_cell_column(document, clamped)
}

document_select_span :: proc(document: ^Document, anchor, head: Position) {
    clamped_anchor := document_clamp(document, anchor)
    clamped_head := document_clamp(document, head)
    clear(&document.cursors)
    append(&document.cursors, Cursor{clamped_anchor, clamped_head, document_cell_column(document, clamped_head)})
    document.primary = 0
}

// The double click; the head at the word's end.
document_select_word :: proc(document: ^Document, position: Position) {
    clamped := document_clamp(document, position)
    start, end := word_span(document_line(document, clamped.line), clamped.column)
    document_select_span(document, {clamped.line, start}, {clamped.line, end})
}

document_select_all :: proc(document: ^Document) {
    last := document_line_count(document) - 1
    document_select_span(document, {0, 0}, {last, document_line_length(document, last)})
}

// text may hold newlines. Typing, newline and paste all come here.
document_insert :: proc(document: ^Document, text: string) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        start, end := cursor_range(cursor)
        append(&edits, Edit{document_offset(document, start), document_offset(document, end), text, 0})
    }
    return document_commit(document, edits[:])
}

document_text :: proc(document: ^Document, start, end: Position, allocator := context.allocator) -> string {
    return string(table_read(&document.table, document_offset(document, start), document_offset(document, end), allocator))
}

// Each cursor's selection, or with none selected each cursor's line and its newline.
document_copy :: proc(document: ^Document, allocator := context.allocator) -> string {
    any_selected := false
    for cursor in document.cursors {
        any_selected ||= cursor_has_selection(cursor)
    }
    copied := make([dynamic]string, 0, len(document.cursors), context.temp_allocator)
    for cursor in document.cursors {
        if any_selected && cursor_has_selection(cursor) {
            start, end := cursor_range(cursor)
            append(&copied, document_text(document, start, end, context.temp_allocator))
        } else if !any_selected {
            line := cursor.head.line
            content := document_text(document, {line, 0}, {line, document_line_length(document, line)}, context.temp_allocator)
            append(&copied, strings.concatenate({content, "\n"}, context.temp_allocator))
        }
    }
    return strings.join(copied[:], any_selected ? "\n" : "", allocator)
}

// Each cursor's selection, or its whole line with none.
document_cut :: proc(document: ^Document) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        start, end := cursor_range(cursor)
        if !cursor_has_selection(cursor) {
            line := cursor.head.line
            start = {line, 0}
            end = line < document_line_count(document) - 1 ? Position{line + 1, 0} : Position{line, document_line_length(document, line)}
        }
        append(&edits, Edit{document_offset(document, start), document_offset(document, end), "", 0})
    }
    return document_commit(document, edits[:])
}

// The rune at position; none at a line's end.
document_character_at :: proc(document: ^Document, position: Position) -> (character: rune, ok: bool) {
    source := document_line(document, position.line)
    if position.column >= len(source) {
        return
    }
    character, _ = utf8.decode_rune(source[position.column:])
    return character, true
}

// The rune before position and its size; none at a line's start.
document_character_before :: proc(document: ^Document, position: Position) -> (character: rune, size: int, ok: bool) {
    source := document_line(document, position.line)
    if position.column <= 0 {
        return
    }
    character, size = utf8.decode_last_rune(source[:min(position.column, len(source))])
    return character, max(size, 1), true
}

// The selection, else the rune to the left, else a join with the line above. Inside an empty
// pair, both halves go.
document_backspace :: proc(document: ^Document) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        head := cursor.head
        if cursor_has_selection(cursor) {
            start, end := cursor_range(cursor)
            append(&edits, Edit{document_offset(document, start), document_offset(document, end), "", 0})
        } else if before, size, ok := document_character_before(document, head); ok {
            start := document_offset(document, {head.line, head.column - size})
            end := document_offset(document, head)
            close, pairs := pair_close(before)
            if after, has_after := document_character_at(document, head); pairs && has_after && after == close {
                end += utf8.rune_size(close)
            }
            append(&edits, Edit{start, end, "", 0})
        } else if head.line > 0 {
            above := head.line - 1
            append(&edits, Edit{document_offset(document, {above, document_line_length(document, above)}), document_offset(document, head), "", 0})
        }
    }
    return document_commit(document, edits[:])
}

// The selection, else the rune to the right, else the line below pulled up.
document_delete :: proc(document: ^Document) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        head := cursor.head
        if cursor_has_selection(cursor) {
            start, end := cursor_range(cursor)
            append(&edits, Edit{document_offset(document, start), document_offset(document, end), "", 0})
        } else if head.column < document_line_length(document, head.line) {
            _, size := utf8.decode_rune(document_line(document, head.line)[head.column:])
            append(&edits, Edit{document_offset(document, head), document_offset(document, head) + max(size, 1), "", 0})
        } else if head.line < document_line_count(document) - 1 {
            append(&edits, Edit{document_offset(document, head), document_offset(document, {head.line + 1, 0}), "", 0})
        }
    }
    return document_commit(document, edits[:])
}

// The word to the left, or a join with the line above at column 0.
document_delete_word_back :: proc(document: ^Document) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        head := cursor.head
        if cursor_has_selection(cursor) {
            start, end := cursor_range(cursor)
            append(&edits, Edit{document_offset(document, start), document_offset(document, end), "", 0})
        } else if head.column > 0 {
            to := word_left(document_line(document, head.line), head.column)
            append(&edits, Edit{document_offset(document, {head.line, to}), document_offset(document, head), "", 0})
        } else if head.line > 0 {
            above := head.line - 1
            append(&edits, Edit{document_offset(document, {above, document_line_length(document, above)}), document_offset(document, head), "", 0})
        }
    }
    return document_commit(document, edits[:])
}

// The word to the right, or a join with the line below at the line's end.
document_delete_word_forward :: proc(document: ^Document) -> bool {
    edits := make([dynamic]Edit, 0, len(document.cursors), context.temp_allocator)
    for cursor in edit_cursors(document) {
        head := cursor.head
        if cursor_has_selection(cursor) {
            start, end := cursor_range(cursor)
            append(&edits, Edit{document_offset(document, start), document_offset(document, end), "", 0})
        } else if head.column < document_line_length(document, head.line) {
            to := word_right(document_line(document, head.line), head.column)
            append(&edits, Edit{document_offset(document, head), document_offset(document, {head.line, to}), "", 0})
        } else if head.line < document_line_count(document) - 1 {
            append(&edits, Edit{document_offset(document, head), document_offset(document, {head.line + 1, 0}), "", 0})
        }
    }
    return document_commit(document, edits[:])
}

// Only the primary moves. select extends; a plain move with a selection lands on the side it
// moves toward. count is for up and down.
document_move :: proc(document: ^Document, motion: Motion, select: bool, count := 1) {
    cursor := &document.cursors[document.primary]
    head := cursor.head
    switch motion {
    case .Left:
        if !select && cursor_has_selection(cursor^) {
            start, _ := cursor_range(cursor^)
            cursor_place(cursor, start, false)
        } else {
            cursor_place(cursor, position_left(document, head), select)
        }
    case .Right:
        if !select && cursor_has_selection(cursor^) {
            _, end := cursor_range(cursor^)
            cursor_place(cursor, end, false)
        } else {
            cursor_place(cursor, position_right(document, head), select)
        }
    case .Word_Left:
        cursor_place(cursor, {head.line, word_left(document_line(document, head.line), head.column)}, select)
    case .Word_Right:
        cursor_place(cursor, {head.line, word_right(document_line(document, head.line), head.column)}, select)
    case .Home:
        // the indent first, column 0 on the second press
        indent := line_indent_columns(document_line(document, head.line))
        cursor_place(cursor, {head.line, head.column == indent ? 0 : indent}, select)
    case .End:
        cursor_place(cursor, {head.line, document_line_length(document, head.line)}, select)
    case .Document_Start:
        cursor_place(cursor, {0, 0}, select)
    case .Document_End:
        last := document_line_count(document) - 1
        cursor_place(cursor, {last, document_line_length(document, last)}, select)
    case .Up, .Down:
        line := clamp(head.line + (motion == .Up ? -count : count), 0, document_line_count(document) - 1)
        if line != head.line {
            cursor_place(cursor, {line, document_byte_column(document, line, cursor.goal)}, select)
        }
        return  // the goal stays
    case .Paragraph_Up, .Paragraph_Down:
        step := motion == .Paragraph_Up ? -1 : 1
        last := document_line_count(document) - 1
        line := head.line + step
        for line > 0 && line < last && line_blank(document, line) {
            line += step
        }
        for line > 0 && line < last && !line_blank(document, line) {
            line += step
        }
        line = clamp(line, 0, last)
        cursor_place(cursor, {line, line == last && step > 0 ? document_line_length(document, line) : 0}, select)
    }
    cursor.goal = document_cell_column(document, cursor.head)
}

// Empty, or only spaces and tabs.
@(private = "file")
line_blank :: proc(document: ^Document, line: int) -> bool {
    text := document_line(document, line)
    return line_indent_columns(text) == len(text)
}

// Back to front, so each edit sits after the ones still to come, then the cursors collapse onto
// each edit's end. Overlapping edits fuse first. batch keeps what each edit removed and where its
// text landed, for the undo.
@(private = "package")
apply :: proc(document: ^Document, edits_given: []Edit) -> (changed: bool, batch: Batch) {
    if len(edits_given) == 0 {
        return
    }
    edits := slice.clone(edits_given, context.temp_allocator)
    slice.sort_by(edits, proc(first, second: Edit) -> bool {
        return first.start != second.start ? first.start < second.start : first.end < second.end
    })
    // Two carets in one word reach the same word start, so overlaps fuse into their union.
    kept := 0
    for read in 1 ..< len(edits) {
        current, next := &edits[kept], edits[read]
        if next.start < current.end {
            current.end = max(current.end, next.end)
            current.text = strings.concatenate({current.text, next.text}, context.temp_allocator)
            current.caret_shift = next.caret_shift
            continue
        }
        kept += 1
        edits[kept] = next
    }
    edits = edits[:kept + 1]

    // Where each edit's text lands once the batch is done: the edits before it move it.
    landed := make([]int, len(edits), context.temp_allocator)
    shift := 0
    for edit, index in edits {
        landed[index] = edit.start + shift
        shift += len(edit.text) - (edit.end - edit.start)
    }
    removed := make([]string, len(edits), context.temp_allocator)
    for index := len(edits) - 1; index >= 0; index -= 1 {
        edit := edits[index]
        changed ||= edit.start != edit.end || len(edit.text) > 0
        removed[index] = string(table_read(&document.table, edit.start, edit.end, context.temp_allocator))
        start_position, old_end_position := document_position(document, edit.start), document_position(document, edit.end)
        table_splice(&document.table, edit.start, edit.end, transmute([]u8)edit.text)
        new_end := edit.start + len(edit.text)
        if edit.start != edit.end || new_end != edit.start {
            append(&document.changes, Change{edit.start, edit.end, new_end, start_position, old_end_position, document_position(document, new_end)})
        }
    }
    for edit, index in edits {
        if removed[index] != "" || edit.text != "" {
            append(&batch.operations, Operation{edit.start, landed[index], strings.clone(removed[index]), strings.clone(edit.text)})
        }
    }
    clear(&document.cursors)
    for edit, index in edits {
        position := document_position(document, landed[index] + len(edit.text))
        position.column = clamp(position.column - edit.caret_shift, 0, document_line_length(document, position.line))
        clamped := document_clamp(document, position)
        append(&document.cursors, Cursor{clamped, clamped, document_cell_column(document, clamped)})
    }
    document.primary = 0
    cursors_merge(document)
    return
}

// One range per distinct selection: two cursors on one spot are one edit, not two.
@(private = "file")
edit_cursors :: proc(document: ^Document) -> []Cursor {
    distinct_cursors := make([dynamic]Cursor, 0, len(document.cursors), context.temp_allocator)
    next: for cursor in document.cursors {
        for seen in distinct_cursors {
            if seen.anchor == cursor.anchor && seen.head == cursor.head {
                continue next
            }
        }
        append(&distinct_cursors, cursor)
    }
    return distinct_cursors[:]
}

// CRLF to LF and one trailing newline dropped. Temp-allocated, or text itself when nothing goes.
@(private = "file")
normalize :: proc(text: string) -> []u8 {
    if !strings.contains(text, "\r") {
        return transmute([]u8)(strings.has_suffix(text, "\n") ? text[:len(text) - 1] : text)
    }
    kept := make([dynamic]u8, 0, len(text), context.temp_allocator)
    for index in 0 ..< len(text) {
        if text[index] == '\r' && index + 1 < len(text) && text[index + 1] == '\n' {
            continue
        }
        append(&kept, text[index])
    }
    if len(kept) > 0 && kept[len(kept) - 1] == '\n' {
        pop(&kept)
    }
    return kept[:]
}

@(private = "file")
cursor_place :: proc(cursor: ^Cursor, to: Position, select: bool) {
    cursor.head = to
    if !select {
        cursor.anchor = to
    }
}

// One rune left or right, across line ends.
@(private = "file")
position_left :: proc(document: ^Document, position: Position) -> Position {
    if _, size, ok := document_character_before(document, position); ok {
        return {position.line, position.column - size}
    }
    if position.line > 0 {
        return {position.line - 1, document_line_length(document, position.line - 1)}
    }
    return position
}

@(private = "file")
position_right :: proc(document: ^Document, position: Position) -> Position {
    source := document_line(document, position.line)
    if position.column < len(source) {
        _, size := utf8.decode_rune(source[position.column:])
        return {position.line, position.column + max(size, 1)}
    }
    if position.line < document_line_count(document) - 1 {
        return {position.line + 1, 0}
    }
    return position
}

// Sorted by start; overlapping or touching ones fuse.
@(private = "package")
cursors_merge :: proc(document: ^Document) {
    if len(document.cursors) <= 1 {
        return
    }
    slice.sort_by(document.cursors[:], proc(first, second: Cursor) -> bool {
        first_start, _ := cursor_range(first)
        second_start, _ := cursor_range(second)
        return position_less(first_start, second_start)
    })
    kept := 0
    for read in 1 ..< len(document.cursors) {
        kept_start, kept_end := cursor_range(document.cursors[kept])
        read_start, read_end := cursor_range(document.cursors[read])
        if position_less(kept_end, read_start) {
            kept += 1
            document.cursors[kept] = document.cursors[read]
        } else if position_less(kept_end, read_end) {
            document.cursors[kept] = Cursor{kept_start, read_end, document_cell_column(document, read_end)}
        }
    }
    resize(&document.cursors, kept + 1)
    document.primary = clamp(document.primary, 0, kept)
}
