// A document with fields, then steps on it. Prints the text, | for each line break, the caret's
// char, and each field as START-END.
// Usage: helper <text, | for line breaks> <fields: START-END[e][1],...; e takes edits, 1 one line>
//        <step>...; a step is "type TEXT" (| for line breaks), "back", "word_back", "up", "down", "undo", "at N"
//        (the caret put there) or "whole TEXT" (the text replaced whole).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../../pearuser/src/helix"

main :: proc() {
    given, _ := strings.replace_all(os.args[1], "|", "\n")
    document := helix.open(given)
    fields := make([dynamic]helix.Field)
    for spec in strings.split(os.args[2], ",") {
        span, _, flags := strings.partition(strings.trim_right(spec, "e1"), "-")
        start, _ := strconv.parse_uint(span)
        end, _ := strconv.parse_uint(flags)
        append(&fields, helix.Field{start, end, strings.contains(spec, "e"), strings.contains(spec, "1")})
    }
    helix.fields_set(document, fields[:])
    for step in os.args[3:] {
        kind, _, argument := strings.partition(step, " ")
        switch kind {
        case "type":
            typed, _ := strings.replace_all(argument, "|", "\n")
            helix.insert(document, typed)
        case "back": helix.delete(document, .Character_Left)
        case "word_back": helix.delete(document, .Word_Start_Previous)
        case "up": helix.move(document, .Line_Up)
        case "down": helix.move(document, .Line_Down)
        case "undo": helix.undo(document)
        case "at":
            at, _ := strconv.parse_int(argument)
            helix.select(document, at, at)
        case "whole":
            whole, _ := strings.replace_all(argument, "|", "\n")
            helix.replace_whole(document, whole)
        }
    }
    shown, _ := strings.replace_all(helix.text(document, context.temp_allocator), "\n", "|")
    fmt.printf("%s\t%d\t", shown, helix.range(document, helix.primary(document)).head)
    for field in helix.fields(document) {
        fmt.printf("%d-%d ", field.start, field.end)
    }
    fmt.println()
}
