package grammar

import "core:strings"

// A Lua pattern, as #lua-match? takes it, as a core:text/regex expression that matches the same
// texts. A match is only tested for, never read, so - (the shortest repeat) is written as *. No
// expression for %b, %f, back references, %c, a %A-style class inside a set, or a byte past ASCII:
// Lua's patterns go by bytes, and the regex by runes.
lua_pattern_regex :: proc(pattern: string, allocator := context.allocator) -> (expression: string, ok: bool) {
    for character in transmute([]u8)pattern {
        if character >= 0x80 {
            return
        }
    }
    written := strings.builder_make(allocator)
    index := 0
    if strings.has_prefix(pattern, "^") {
        strings.write_byte(&written, '^')
        index = 1
    }
    after_item := false  // a quantifier here repeats the single character class before it
    for index < len(pattern) {
        character := pattern[index]
        switch {
        case character == '%':
            if index + 1 == len(pattern) {
                return
            }
            escaped := pattern[index + 1]
            if class, known := lua_class(escaped); known {
                strings.write_string(&written, class)
            } else if lua_class_letter(escaped) || is_alphanumeric(escaped) {
                return
            } else {
                regex_literal_write(&written, escaped)
            }
            index += 2
            after_item = true
        case character == '[':
            index = lua_set_write(&written, pattern, index) or_return
            after_item = true
        case character == '$' && index == len(pattern) - 1:
            strings.write_byte(&written, '$')
            index += 1
        case after_item && strings.index_byte("*+?-", character) >= 0:
            strings.write_byte(&written, character == '-' ? '*' : character)
            index += 1
            after_item = false
        case character == '(' || character == ')':
            strings.write_byte(&written, character)
            index += 1
            after_item = false
        case character == '.':
            strings.write_byte(&written, '.')
            index += 1
            after_item = true
        case:
            regex_literal_write(&written, character)
            index += 1
            after_item = true
        }
    }
    return strings.to_string(written), true
}

// From the [ at index to past its ]: Lua's set as a regex class.
@(private = "file")
lua_set_write :: proc(written: ^strings.Builder, pattern: string, start: int) -> (next: int, ok: bool) {
    index := start + 1
    strings.write_byte(written, '[')
    if index < len(pattern) && pattern[index] == '^' {
        strings.write_byte(written, '^')
        index += 1
    }
    first := true  // a ] first in the set is one of its characters
    for index < len(pattern) {
        character := pattern[index]
        if character == ']' && !first {
            strings.write_byte(written, ']')
            return index + 1, true
        }
        first = false
        if character == '%' {
            if index + 1 == len(pattern) {
                return
            }
            escaped := pattern[index + 1]
            if class, known := lua_class(escaped); known {
                if class[0] != '[' || class[1] == '^' {
                    return  // a complement inside a set
                }
                strings.write_string(written, class[1:len(class) - 1])
            } else if lua_class_letter(escaped) || is_alphanumeric(escaped) {
                return
            } else {
                class_literal_write(written, escaped)
            }
            index += 2
            continue
        }
        if index + 2 < len(pattern) && pattern[index + 1] == '-' && pattern[index + 2] != ']' {
            class_literal_write(written, character)
            strings.write_byte(written, '-')
            class_literal_write(written, pattern[index + 2])
            index += 3
            continue
        }
        class_literal_write(written, character)
        index += 1
    }
    return  // no ]
}

// %letter as a class; an upper case letter is the complement.
@(private = "file")
lua_class :: proc(letter: u8) -> (class: string, ok: bool) {
    switch letter {
    case 'a': return "[A-Za-z]", true
    case 'A': return "[^A-Za-z]", true
    case 'd': return "[0-9]", true
    case 'D': return "[^0-9]", true
    case 'l': return "[a-z]", true
    case 'L': return "[^a-z]", true
    case 'u': return "[A-Z]", true
    case 'U': return "[^A-Z]", true
    case 's': return "[\t\n\v\f\r ]", true
    case 'S': return "[^\t\n\v\f\r ]", true
    case 'w': return "[0-9A-Za-z]", true
    case 'W': return "[^0-9A-Za-z]", true
    case 'x': return "[0-9A-Fa-f]", true
    case 'X': return "[^0-9A-Fa-f]", true
    case 'p': return "[!-/:-@\\[-`{-~]", true
    case 'P': return "[^!-/:-@\\[-`{-~]", true
    case 'g': return "[!-~]", true
    case 'G': return "[^!-~]", true
    }
    return
}

// A letter Lua gives a meaning after %: a class, or %b and %f.
@(private = "file")
lua_class_letter :: proc(letter: u8) -> bool {
    return strings.index_byte("aAcCdDgGlLpPsSuUwWxXbf", letter) >= 0
}

@(private = "file")
is_alphanumeric :: proc(character: u8) -> bool {
    return (character >= '0' && character <= '9') || (character >= 'A' && character <= 'Z') || (character >= 'a' && character <= 'z')
}

// # too: core:text/regex takes a bare one for a comment.
@(private = "file")
regex_literal_write :: proc(written: ^strings.Builder, character: u8) {
    if strings.index_byte("\\.^$|?*+()[]{}#", character) >= 0 {
        strings.write_byte(written, '\\')
    }
    strings.write_byte(written, character)
}

// A #match? regex with each bare # outside a class escaped, which core:text/regex would take for a
// comment.
query_regex :: proc(expression: string, allocator := context.allocator) -> string {
    written := strings.builder_make(allocator)
    in_class := false
    for index := 0; index < len(expression); index += 1 {
        character := expression[index]
        switch {
        case character == '\\' && index + 1 < len(expression):
            strings.write_byte(&written, character)
            index += 1
            character = expression[index]
        case character == '[':
            in_class = true
        case character == ']':
            in_class = false
        case character == '#' && !in_class:
            strings.write_byte(&written, '\\')
        }
        strings.write_byte(&written, character)
    }
    return strings.to_string(written)
}

@(private = "file")
class_literal_write :: proc(written: ^strings.Builder, character: u8) {
    if strings.index_byte("\\]^-[", character) >= 0 {
        strings.write_byte(written, '\\')
    }
    strings.write_byte(written, character)
}
