// A desktop entry's Exec line as its words, quoted as the desktop entry spec has it.
package exec_line

import "core:strings"

// Words split on spaces and tabs. "..." holds one word, spaces and all; inside it \ before
// ", `, $ or \ stands for that character, and before anything else for itself. ok is false for an
// unended quote.
words :: proc(line: string, allocator := context.allocator) -> (result: []string, ok: bool) {
    list := make([dynamic]string, allocator)
    word := strings.builder_make(context.temp_allocator)
    in_word, quoted := false, false
    for index := 0; index < len(line); index += 1 {
        character := line[index]
        switch {
        case quoted && character == '\\' && index + 1 < len(line) && strings.index_byte("\"`$\\", line[index + 1]) >= 0:
            index += 1
            strings.write_byte(&word, line[index])
        case character == '"':
            quoted = !quoted
            in_word = true
        case !quoted && (character == ' ' || character == '\t'):
            if in_word {
                append(&list, strings.clone(strings.to_string(word), allocator))
                strings.builder_reset(&word)
                in_word = false
            }
        case:
            strings.write_byte(&word, character)
            in_word = true
        }
    }
    if quoted {
        for kept in list {
            delete(kept, allocator)
        }
        delete(list)
        return nil, false
    }
    if in_word {
        append(&list, strings.clone(strings.to_string(word), allocator))
    }
    return list[:], true
}
