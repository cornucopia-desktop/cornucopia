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

// One cell per rune. Temp-allocated.
line_runes :: proc(document: ^helix.Document, line: int) -> []rune {
    return utf8.string_to_runes(helix.line(document, line), context.temp_allocator)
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
