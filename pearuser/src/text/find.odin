// A find over a text (ws.md decision 38): its matches, lit while it is up, and where it started.
package text

import "core:fmt"
import "core:slice"
import "core:text/regex"
import "core:unicode/utf8"
import "../helix"

// The selection and the view a find started from, to go back to.
Place :: struct {
    ranges:              []helix.Range,
    primary:             int,
    top_line, left_cell: int,
}

place_keep :: proc(text: ^Text) -> Place {
    ranges := make([]helix.Range, helix.range_count(text.document))
    for &range, index in ranges {
        range = helix.range(text.document, index)
    }
    return {ranges, helix.primary(text.document), text.top_line, text.left_cell}
}

place_restore :: proc(text: ^Text, place: Place) {
    helix.commit(text.document)
    helix.select_ranges(text.document, place.ranges, place.primary)
    text.top_line, text.left_cell = place.top_line, place.left_cell
}

place_free :: proc(place: Place) {
    delete(place.ranges)
}

// The text every range holds, when they hold the same, on one line and not empty.
// Temp-allocated.
selections_alike :: proc(text: ^Text) -> (shared: string, ok: bool) {
    for range in shown_ranges(text.document) {
        if range.start == range.end || range.start.line != range.end.line {
            return "", false
        }
        each := utf8.runes_to_string(line_runes(text.document, range.start.line)[range.start.column:range.end.column], context.temp_allocator)
        if shared != "" && each != shared {
            return "", false
        }
        shared = each
    }
    return shared, true
}

// query's matches become the lit ones; how many.
find :: proc(text: ^Text, query: string) -> int {
    clear(&text.found)
    append(&text.found, ..helix.find(text.document, query))
    return len(text.found)
}

find_clear :: proc(text: ^Text) {
    clear(&text.found)
}

// The match selected, and scrolled to.
found_select :: proc(text: ^Text, index: int) {
    match := text.found[index]
    helix.commit(text.document)
    helix.select(text.document, int(match.anchor), int(match.head))
    text.moved = true
}

// One caret at the match's start.
found_caret :: proc(text: ^Text, index: int) {
    start := int(text.found[index].anchor)
    caret_put(text, start)
}

// Every match of query selected; false when there is none.
matches_select :: proc(text: ^Text, query: string) -> bool {
    return ranges_select(text, helix.find(text.document, query))
}

// Every match of pattern, a regular expression, selected; empty matches are passed over. The
// problem, else "".
regex_select :: proc(text: ^Text, pattern: string) -> string {
    searched := contents(text)
    matches, problem := regex.create_iterator(searched, pattern, {.Multiline, .Unicode}, context.temp_allocator, context.temp_allocator)
    if problem != nil {
        return fmt.tprintf("%s is no regular expression", pattern)
    }
    ranges := make([dynamic]helix.Range, context.temp_allocator)
    byte_at, char_at := 0, 0  // where the last match started, in both
    for capture in regex.match_iterator(&matches) {
        from, to := capture.pos[0][0], capture.pos[0][1]
        char_at += utf8.rune_count(searched[byte_at:from])
        byte_at = from
        if to > from {
            append(&ranges, helix.Range{uint(char_at), uint(char_at + utf8.rune_count(searched[from:to]))})
        }
    }
    if !ranges_select(text, ranges[:]) {
        return fmt.tprintf("%s matches nothing", pattern)
    }
    return ""
}

@(private = "file")
ranges_select :: proc(text: ^Text, ranges: []helix.Range) -> bool {
    if len(ranges) == 0 {
        return false
    }
    helix.commit(text.document)
    helix.select_ranges(text.document, ranges, 0)
    text.moved = true
    return true
}

// Every match selected; the view follows primary's.
found_select_all :: proc(text: ^Text, primary: int) {
    helix.commit(text.document)
    helix.select_ranges(text.document, text.found[:], primary)
    text.moved = true
}

// The first match at or past the place's caret; the first of all when none is.
found_after :: proc(text: ^Text, place: Place) -> int {
    head := place.ranges[place.primary].head
    index, _ := slice.binary_search_by(text.found[:], head, proc(match: helix.Range, head: uint) -> slice.Ordering {
        return match.anchor < head ? .Less : .Greater
    })
    return index < len(text.found) ? index : 0
}

// The match's line, its bytes of the match, and its number from 1. Temp-allocated.
found_line :: proc(text: ^Text, index: int) -> (line: string, start, end, number: int) {
    match := text.found[index]
    from, to := position_of(text.document, int(match.anchor)), position_of(text.document, int(match.head))
    line = helix.line(text.document, from.line)
    start = max(utf8.rune_offset(line, from.column), 0)
    end = to.line == from.line ? utf8.rune_offset(line, to.column) : -1
    return line, start, end < 0 ? len(line) : end, from.line + 1
}

// The lit matches from char first on, up to char last.
@(private)
found_between :: proc(text: ^Text, first, last: int) -> []helix.Range {
    from, _ := slice.binary_search_by(text.found[:], uint(first), proc(match: helix.Range, first: uint) -> slice.Ordering {
        return match.head <= first ? .Less : .Greater
    })
    to := from
    for to < len(text.found) && int(text.found[to].anchor) < last {
        to += 1
    }
    return text.found[from:to]
}
