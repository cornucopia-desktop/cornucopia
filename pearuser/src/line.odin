// Lines shaped like eloq's: a source, |blocks| and ?gates?, a sink.
package pearuser

import "core:fmt"
import "core:strings"

Step_Kind :: enum {
    Block,
    Gate,
}

Step :: struct {
    kind: Step_Kind,
    text: string,  // the closing | or ? is the first one outside shell quotes
}

Line :: struct {
    source, sink: string,
    steps:        [dynamic]Step,
}

// The source is the first word and the sink the last; only steps lie between.
line_parse :: proc(typed: string) -> (line: Line, problem: string, ok: bool) {
    text := strings.trim_space(typed)
    position := 0
    word_end := word_end_find(text, position)
    line.source = text[:word_end]
    if line.source == "" {
        return line, "a line starts with a source", false
    }
    position = word_end
    for {
        position = space_skip(text, position)
        if position == len(text) {
            return line, "a line ends in a sink", false
        }
        opener := text[position]
        if opener != '|' && opener != '?' {
            break
        }
        end, closed := step_end_find(text, position + 1, opener)
        if !closed {
            return line, fmt.tprintf("a step opened by %c is never closed", opener), false
        }
        kind := opener == '|' ? Step_Kind.Block : .Gate
        append(&line.steps, Step{kind, strings.trim_space(text[position + 1:end])})
        position = end + 1
    }
    word_end = word_end_find(text, position)
    line.sink = text[position:word_end]
    if space_skip(text, word_end) != len(text) {
        return line, fmt.tprintf("only steps lie between a source and a sink, not %s", line.sink), false
    }
    return line, "", true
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

// A step's first word names a Lua function, else the step runs with sh -c. A shell step is a
// child off the frame loop; the line waits on it.
// (hole line-run :tags pearuser :sev gap :needs (line-ends lua-functions)) no line runs.
line_run :: proc(pearuser: ^Pearuser, line: ^Line) {
}

// sel, src, clip, status, tab: names and which view reads or writes each are open (ws.md).
// (hole line-ends :tags pearuser :sev gap) no source gives a value and no sink takes one.
source_read :: proc(pearuser: ^Pearuser, name: string) -> (value: []u8, ok: bool) {
    return nil, false
}

sink_write :: proc(pearuser: ^Pearuser, name: string, value: []u8) -> (ok: bool) {
    return false
}
