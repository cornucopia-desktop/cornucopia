package text

import "core:unicode/utf8"
import "../helix"

// A line and a char column. The text is helix's (../helix), in chars; one cell per char.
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
    return helix.line_start(document, line) + clamp(position.column, 0, utf8.rune_count(helix.line(document, line)))
}

// One cell per rune. offsets has one more entry than runes, the line's byte length, so a cell
// range needs no case at the end. Temp-allocated.
Cells :: struct {
    runes:   []rune,
    offsets: []int,
}

line_cells :: proc(document: ^helix.Document, line: int) -> Cells {
    source := helix.line(document, line)
    runes := make([dynamic]rune, 0, len(source), context.temp_allocator)
    offsets := make([dynamic]int, 0, len(source) + 1, context.temp_allocator)
    for character, index in source {
        append(&runes, character)
        append(&offsets, index)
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

// Its leading spaces and tabs.
line_indent :: proc(line: string) -> string {
    for character, index in line {
        if character != ' ' && character != '\t' {
            return line[:index]
        }
    }
    return line
}
