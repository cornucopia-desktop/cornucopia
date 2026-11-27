// Lines shaped like eloq's: a source, then |blocks|, ?gates? and names, then a sink, each piping
// into the next. A name between steps is written and the value goes on.
package pearuser

import "core:fmt"
import "core:strconv"
import "core:strings"

Place_Name :: distinct string
Literal :: distinct string  // a quoted source, its quotes taken off
Block :: distinct string
Gate :: distinct string

Step :: union #no_nil {
    Block,
    Gate,
    Place_Name,
}

Line :: struct {
    source: union #no_nil {
        Place_Name,
        Literal,
    },
    steps:  [dynamic]Step,
    sink:   Place_Name,
}

// Temp-allocated.
line_parse :: proc(typed: string) -> (line: Line, problem: string, ok: bool) {
    context.allocator = context.temp_allocator
    text := strings.trim_space(typed)
    position: int
    if strings.has_prefix(text, "'") || strings.has_prefix(text, "\"") {
        literal, end, closed := literal_read(text)
        if !closed {
            return line, "a quoted source is never closed", false
        }
        line.source, position = literal, end
    } else {
        position = word_end_find(text, 0)
        if position == 0 {
            return line, "a line starts with a source", false
        }
        line.source = Place_Name(text[:position])
    }
    for {
        position = space_skip(text, position)
        if position == len(text) {
            break
        }
        opener := text[position]
        if opener != '|' && opener != '?' {
            word_end := word_end_find(text, position)
            append(&line.steps, Place_Name(text[position:word_end]))
            position = word_end
            continue
        }
        end, closed := step_end_find(text, position + 1, opener)
        if !closed {
            return line, fmt.tprintf("a step opened by %c is never closed", opener), false
        }
        step_text := strings.trim_space(text[position + 1:end])
        append(&line.steps, opener == '|' ? Step(Block(step_text)) : Step(Gate(step_text)))
        position = end + 1
    }
    sink, ends_in_name := pop_safe(&line.steps)
    line.sink, ends_in_name = sink.(Place_Name)
    if !ends_in_name {
        return line, "a line ends in a sink", false
    }
    return line, "", true
}

// Runs it on the spot. A problem stops it and goes to the status line.
line_run :: proc(pearuser: ^Pearuser, line: Line) {
    value, problem: string
    ok: bool
    switch source in line.source {
    case Literal:
        value, ok = string(source), true
    case Place_Name:
        value, problem, ok = place_read(pearuser, string(source))
    }
    for step in line.steps {
        if !ok {
            break
        }
        switch step in step {
        case Block:
            value, problem, ok = block_run(value, string(step))
        case Gate:
            problem, ok = "gates do not run yet", false
        case Place_Name:
            problem, ok = place_write(pearuser, string(step), value)
        }
    }
    if ok {
        problem, ok = place_write(pearuser, string(line.sink), value)
    }
    if !ok {
        say(pearuser, problem)
    }
}

// Parses typed and runs it.
line_parse_run :: proc(pearuser: ^Pearuser, typed: string) {
    line, problem, ok := line_parse(typed)
    if !ok {
        say(pearuser, problem)
        return
    }
    line_run(pearuser, line)
}

// A signed number adds itself to the value. A step's first word names a Lua function, else the
// step runs with sh -c. Temp-allocated.
// (hole line-run :tags pearuser :sev gap :needs (lua-functions)) Lua and shell steps do not run; only number blocks do.
@(private = "file")
block_run :: proc(value, step: string) -> (result, problem: string, ok: bool) {
    if strings.has_prefix(step, "+") || strings.has_prefix(step, "-") {
        if added, is_number := strconv.parse_int(step); is_number {
            number, value_is_number := strconv.parse_int(strings.trim_space(value))
            if !value_is_number {
                return "", fmt.tprintf("%s adds to a number, not %q", step, value), false
            }
            return fmt.tprint(number + added), "", true
        }
    }
    return "", fmt.tprintf("Lua and shell steps do not run yet: %s", step), false
}

// '' keeps its text as is; "" takes \" and \\.
@(private = "file")
literal_read :: proc(text: string) -> (literal: Literal, end: int, closed: bool) {
    quote := text[0]
    built := strings.builder_make()
    for end = 1; end < len(text); end += 1 {
        character := text[end]
        if character == quote {
            return Literal(strings.to_string(built)), end + 1, true
        }
        if quote == '"' && character == '\\' && end + 1 < len(text) {
            end += 1
            character = text[end]
        }
        strings.write_byte(&built, character)
    }
    return
}

@(private = "file")
space_skip :: proc(text: string, position: int) -> int {
    position := position
    for position < len(text) && (text[position] == ' ' || text[position] == '\t') {
        position += 1
    }
    return position
}

@(private = "file")
word_end_find :: proc(text: string, position: int) -> int {
    position := position
    for position < len(text) && !strings.contains_rune(" \t|?", rune(text[position])) {
        position += 1
    }
    return position
}

Quote :: enum {
    Outside,
    Single,
    Double,
}

// The first closer outside shell quotes and backslashes.
@(private = "file")
step_end_find :: proc(text: string, position: int, closer: u8) -> (end: int, closed: bool) {
    quote := Quote.Outside
    for end = position; end < len(text); end += 1 {
        character := text[end]
        switch {
        case quote == .Single:
            quote = character == '\'' ? .Outside : quote
        case character == '\\':
            end += 1
        case quote == .Double:
            quote = character == '"' ? .Outside : quote
        case character == '\'':
            quote = .Single
        case character == '"':
            quote = .Double
        case character == closer:
            return end, true
        }
    }
    return end, false
}
