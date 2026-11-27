// Parsers for the text the system's commands print.
package figer

import "core:strings"

// `nmcli -t`'s fields: split on ':', where a field's own ':' and '\' come after a '\'.
colon_fields :: proc(line: string) -> []string {
    fields := make([dynamic]string, context.temp_allocator)
    field := strings.builder_make(context.temp_allocator)
    escaped := false
    for character in line {
        switch {
        case escaped:
            strings.write_rune(&field, character)
            escaped = false
        case character == '\\':
            escaped = true
        case character == ':':
            append(&fields, strings.clone(strings.to_string(field), context.temp_allocator))
            strings.builder_reset(&field)
        case:
            strings.write_rune(&field, character)
        }
    }
    append(&fields, strings.to_string(field))
    return fields[:]
}

// The value of the first "key: value" line with key, indented or not, as `upower -i` and
// `bluetoothctl info` print them.
field_value :: proc(output, key: string) -> (value: string, found: bool) {
    text := output
    for line in strings.split_lines_iterator(&text) {
        name, colon, rest := strings.partition(strings.trim_left_space(line), ":")
        if colon != "" && name == key {
            return strings.trim_space(rest), true
        }
    }
    return
}
