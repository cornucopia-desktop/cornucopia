package text

import "core:unicode/utf8"
import "../helix"

// A line and a char column. The text is helix's (../helix), in chars; one cell per char, but a
// tab reaches the next stop of TAB_CELLS.
Position :: struct {
    line, column: int,
}

position_of :: proc(document: ^helix.Document, at: int) -> Position {
    line := helix.line_of(document, at)
    return {line, at - helix.line_start(document, line)}
}

// Held inside the text.
char_of :: proc(document: ^helix.Document, position: Position) -> int {
    line := clamp(position.line, 0, helix.line_count(document) - 1)
    return helix.line_start(document, line) + utf8.rune_count(helix.line_head(document, line, max(position.column, 0)))
}

// The line's first count chars, or all it has. A char takes a cell at least, so the first count
// hold its first count cells. Temp-allocated.
line_runes :: proc(document: ^helix.Document, line: int, count := max(int)) -> []rune {
    return utf8.string_to_runes(helix.line_head(document, line, count), context.temp_allocator)
}

// The cell each column of runes starts at, then the cell past the last. Temp-allocated.
cell_starts :: proc(runes: []rune) -> []int {
    starts := make([]int, len(runes) + 1, context.temp_allocator)
    for character, column in runes {
        starts[column + 1] = character == '\t' ? (starts[column] / helix.TAB_CELLS + 1) * helix.TAB_CELLS : starts[column] + 1
    }
    return starts
}

// The cell position's column starts at.
cell_of :: proc(document: ^helix.Document, position: Position) -> int {
    starts := cell_starts(line_runes(document, position.line, max(position.column, 0)))
    return starts[len(starts) - 1]
}

// The column whose cells hold cell; len(runes) past the last.
column_at :: proc(runes: []rune, cell: int) -> int {
    starts := cell_starts(runes)
    for column in 0 ..< len(runes) {
        if cell < starts[column + 1] {
            return column
        }
    }
    return len(runes)
}

// Its leading spaces and tabs.
line_indent :: proc(line: string) -> string {
    for character, index in line {
        if character != ' ' && character != '\t' {
            return line[:index]
        }
    }
    return line
}
