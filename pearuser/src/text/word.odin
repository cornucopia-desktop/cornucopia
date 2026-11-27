package text

import "core:unicode"
import "core:unicode/utf8"

// Word bounds over one line's bytes, for the word moves, the word deletes and the double click.
// Columns in and out are bytes, and every step is a whole rune.

// Skips a run of space, then one run of a single class: "foo.bar" stops at foo, ., bar.
word_right :: proc(text: []u8, from: int) -> int {
    index := clamp(from, 0, len(text))
    for index < len(text) {
        character, size := utf8.decode_rune(text[index:])
        if class_of(character) != .Space {
            break
        }
        index += max(size, 1)
    }
    if index < len(text) {
        first, _ := utf8.decode_rune(text[index:])
        class := class_of(first)
        for index < len(text) {
            character, size := utf8.decode_rune(text[index:])
            if class_of(character) != class {
                break
            }
            index += max(size, 1)
        }
    }
    return index
}

word_left :: proc(text: []u8, from: int) -> int {
    index := clamp(from, 0, len(text))
    for index > 0 {
        character, size := utf8.decode_last_rune(text[:index])
        if class_of(character) != .Space {
            break
        }
        index -= max(size, 1)
    }
    if index > 0 {
        last, _ := utf8.decode_last_rune(text[:index])
        class := class_of(last)
        for index > 0 {
            character, size := utf8.decode_last_rune(text[:index])
            if class_of(character) != class {
                break
            }
            index -= max(size, 1)
        }
    }
    return index
}

// The run of one class holding column, [start, end): what a double click selects. Past the last
// rune it looks left.
word_span :: proc(text: []u8, column: int) -> (start, end: int) {
    if len(text) == 0 {
        return 0, 0
    }
    index := clamp(column, 0, len(text))
    if index == len(text) {
        _, size := utf8.decode_last_rune(text[:index])
        index -= max(size, 1)
    }
    at, at_size := utf8.decode_rune(text[index:])
    class := class_of(at)
    start, end = index, index + max(at_size, 1)
    for start > 0 {
        character, size := utf8.decode_last_rune(text[:start])
        if class_of(character) != class {
            break
        }
        start -= max(size, 1)
    }
    for end < len(text) {
        character, size := utf8.decode_rune(text[end:])
        if class_of(character) != class {
            break
        }
        end += max(size, 1)
    }
    return
}

// Leading spaces and tabs, which are one byte and one cell each.
line_indent_columns :: proc(line: []u8) -> int {
    count := 0
    for character in line {
        if character != ' ' && character != '\t' {
            break
        }
        count += 1
    }
    return count
}

// Quotes are their own close.
pair_close :: proc(open: rune) -> (close: rune, ok: bool) {
    switch open {
    case '(':
        return ')', true
    case '[':
        return ']', true
    case '{':
        return '}', true
    case '"':
        return '"', true
    case '\'':
        return '\'', true
    case '`':
        return '`', true
    }
    return 0, false
}

@(private = "file")
Character_Class :: enum {
    Space,
    Word,
    Punctuation,
}

@(private = "file")
class_of :: proc(character: rune) -> Character_Class {
    switch {
    case unicode.is_space(character):
        return .Space
    case character == '_' || unicode.is_letter(character) || unicode.is_digit(character):
        return .Word
    }
    return .Punctuation
}
