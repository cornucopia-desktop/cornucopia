// Config forms (decision 12 in ../ws.md): lists, symbols, "text" and `;` comments. A reader only,
// nothing is evaluated. A form is a kind, then `:key value` pairs:
//     (button :icon "󰔎" :run "bar-actions nightlight")
package forms

import "core:os"
import "core:strings"

Symbol :: distinct string
List :: distinct []Value
Value :: union {
    Symbol,
    string,
    List,
}

// Where reading stopped, and why. Lines count from 1.
Problem :: struct {
    line:    int,
    message: string,
}

@(private)
Reader :: struct {
    source:   string,
    position: int,
    line:     int,
}

// Every form in the source, each one a list.
read :: proc(source: string, allocator := context.allocator) -> (found: []List, problem: Problem, ok: bool) {
    context.allocator = allocator
    reader := Reader{source = source, line = 1}
    forms := make([dynamic]List)
    for {
        skip(&reader)
        if reader.position >= len(source) {
            return forms[:], {}, true
        }
        if source[reader.position] != '(' {
            return nil, {reader.line, "a form starts with ("}, false
        }
        value: Value
        if value, problem, ok = read_value(&reader); !ok {
            return nil, problem, false
        }
        append(&forms, value.(List))
    }
}

read_file :: proc(path: string, allocator := context.allocator) -> (found: []List, problem: Problem, ok: bool) {
    source, error := os.read_entire_file_from_path(path, context.temp_allocator)
    if error != nil {
        return nil, {0, "cannot read the file"}, false
    }
    return read(string(source), allocator)
}

// The form's first symbol: what kind of record it is.
kind :: proc(form: List) -> string {
    if len(form) > 0 {
        if symbol, is_symbol := form[0].(Symbol); is_symbol {
            return string(symbol)
        }
    }
    return ""
}

// The value after :key; nil when the form has none.
field :: proc(form: List, key: string) -> Value {
    for index := 1; index + 1 < len(form); index += 1 {
        if symbol, is_symbol := form[index].(Symbol); is_symbol && strings.has_prefix(string(symbol), ":") && string(symbol[1:]) == key {
            return form[index + 1]
        }
    }
    return nil
}

// A field as text, from "text" or a symbol; "" when it is missing or a list.
field_text :: proc(form: List, key: string) -> string {
    #partial switch value in field(form, key) {
    case string:
        return value
    case Symbol:
        return string(value)
    }
    return ""
}

@(private)
skip :: proc(reader: ^Reader) {
    for reader.position < len(reader.source) {
        switch reader.source[reader.position] {
        case '\n':
            reader.line += 1
        case ' ', '\t', '\r':
        case ';':
            for reader.position < len(reader.source) && reader.source[reader.position] != '\n' {
                reader.position += 1
            }
            continue
        case:
            return
        }
        reader.position += 1
    }
}

@(private)
read_value :: proc(reader: ^Reader) -> (value: Value, problem: Problem, ok: bool) {
    source := reader.source
    switch source[reader.position] {
    case '(':
        opened := reader.line
        reader.position += 1
        items := make([dynamic]Value)
        for {
            skip(reader)
            if reader.position >= len(source) {
                return nil, {opened, "this ( is never closed"}, false
            }
            if source[reader.position] == ')' {
                reader.position += 1
                return List(items[:]), {}, true
            }
            item: Value
            if item, problem, ok = read_value(reader); !ok {
                return nil, problem, false
            }
            append(&items, item)
        }
    case ')':
        return nil, {reader.line, "a ) with no ( before it"}, false
    case '"':
        opened := reader.line
        reader.position += 1
        builder := strings.builder_make()
        for reader.position < len(source) {
            character := source[reader.position]
            reader.position += 1
            switch character {
            case '"':
                return strings.to_string(builder), {}, true
            case '\\':
                if reader.position < len(source) {
                    strings.write_byte(&builder, source[reader.position])
                    reader.position += 1
                }
            case '\n':
                reader.line += 1
                strings.write_byte(&builder, character)
            case:
                strings.write_byte(&builder, character)
            }
        }
        return nil, {opened, "this \" is never closed"}, false
    case:
        start := reader.position
        for reader.position < len(source) && strings.index_byte(" \t\r\n();\"", source[reader.position]) < 0 {
            reader.position += 1
        }
        return Symbol(strings.clone(source[start:reader.position])), {}, true
    }
}
