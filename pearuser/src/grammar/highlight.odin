package grammar

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:text/regex"
import ts "../../vendor/odin-tree-sitter"

// slopd's highlighter, without its parse thread: the whole text is parsed again when it changes.
// (hole syntax-on-helix :tags editor :needs (text-on-helix grammars-on-helix) :sev gap) coloring is pearuser's own highlighter on odin-tree-sitter, not helix's Syntax with its queries (injections too).
Highlighter :: struct {
    name:       string,  // the language's, in arena
    loaded:     Loaded,
    highlights: ts.Query,
    predicates: [][]Predicate,  // by pattern, in arena
    arena:      virtual.Arena,
    parser:     ts.Parser,
    cursor:     ts.Query_Cursor,
    tree:       ts.Tree,
    source:     string,  // what tree is of
}

// One change to the text: [start, old_end) became [start, new_end). Points are a line and a byte
// column.
Splice :: struct {
    start, old_end, new_end:                   int,
    start_point, old_end_point, new_end_point: [2]int,
}

// Cells to color: lines, byte columns, and a base16 slot.
Span :: struct {
    start_line, start_column: int,
    end_line, end_column:     int,
    slot:                     int,
}

// A test a capture's text must pass, from a pattern's (#name? ...).
@(private = "file")
Predicate :: struct {
    capture: u32,
    negated: bool,  // #not-name?
    test:    Test,
}

@(private = "file")
Test :: union #no_nil {
    Equal_Text,
    Equal_Capture,
    Any_Of,
    Match,
    Has_Parent,
}

@(private = "file") Equal_Text :: distinct string
@(private = "file") Equal_Capture :: distinct u32
@(private = "file") Any_Of :: distinct []string
@(private = "file") Match :: distinct regex.Regular_Expression
@(private = "file") Has_Parent :: distinct []string  // an ancestor of one of these node types

// Only a grammar with a highlights.scm colors.
highlighter_open :: proc(name, source: string) -> (highlighter: Highlighter, problem: string, ok: bool) {
    loaded, load_problem, loaded_ok := load(name)
    if !loaded_ok {
        return {}, load_problem, false
    }
    highlighter.loaded = loaded
    query, has := highlighter.loaded.highlights.?
    if !has {
        unload(&highlighter.loaded)
        return {}, fmt.tprintf("%s's repository has no highlights.scm, so it gives no colors", name), false
    }
    highlighter.highlights = query
    highlighter.predicates = predicates_read(query, virtual.arena_allocator(&highlighter.arena))
    highlighter.name = strings.clone(name, virtual.arena_allocator(&highlighter.arena))
    highlighter.parser = ts.parser_new()
    ts.parser_set_language(highlighter.parser, highlighter.loaded.language)
    highlighter.cursor = ts.query_cursor_new()
    parse(&highlighter, source)
    return highlighter, "", true
}

highlighter_close :: proc(highlighter: ^Highlighter) {
    ts.tree_delete(highlighter.tree)
    ts.query_cursor_delete(highlighter.cursor)
    ts.parser_delete(highlighter.parser)  // before the unload: it calls the scanner's destroy
    delete(highlighter.source)
    virtual.arena_destroy(&highlighter.arena)
    unload(&highlighter.loaded)
}

// The new source, after its splices in the order they were made: the tree they leave alone is kept.
reparse :: proc(highlighter: ^Highlighter, source: string, splices: []Splice) {
    for splice in splices {
        input_edit := ts.Input_Edit{
            start_byte = u32(splice.start),
            old_end_byte = u32(splice.old_end),
            new_end_byte = u32(splice.new_end),
            start_point = point(splice.start_point),
            old_end_point = point(splice.old_end_point),
            new_end_point = point(splice.new_end_point),
        }
        ts.tree_edit(highlighter.tree, &input_edit)
    }
    parse(highlighter, source)
}

@(private = "file")
parse :: proc(highlighter: ^Highlighter, source: string) {
    old := highlighter.tree
    delete(highlighter.source)
    highlighter.source = strings.clone(source)
    highlighter.tree = ts.parser_parse_string(highlighter.parser, highlighter.source, old)
    if old != nil {
        ts.tree_delete(old)
    }
}

@(private = "file")
point :: proc(line_and_column: [2]int) -> ts.Point {
    return {u32(line_and_column[0]), u32(line_and_column[1])}
}

// The captures over lines [first, last) with a slot, in painting order: largest first, so a
// capture inside another paints over it, and on a tie the later pattern last. Temp-allocated.
spans :: proc(highlighter: ^Highlighter, first, last: int) -> []Span {
    Found :: struct {
        span:    Span,
        size:    u32,
        pattern: u16,
    }
    found := make([dynamic]Found, context.temp_allocator)
    ts.query_cursor_set_point_range(highlighter.cursor, {u32(first), 0}, {u32(last), 0})
    ts.query_cursor_exec(highlighter.cursor, highlighter.highlights, ts.tree_root_node(highlighter.tree))
    for {
        match, index, more := ts.query_cursor_next_capture(highlighter.cursor)
        if !more {
            break
        }
        capture := match.captures[index]
        slot, colored := capture_slot(ts.query_capture_name_for_id(highlighter.highlights, capture.index))
        if !colored || !predicates_hold(highlighter, match) {
            continue
        }
        start, end := ts.node_start_point(capture.node), ts.node_end_point(capture.node)
        append(&found, Found{
            span = {int(start.row), int(start.col), int(end.row), int(end.col), slot},
            size = ts.node_end_byte(capture.node) - ts.node_start_byte(capture.node),
            pattern = match.pattern_index,
        })
    }
    slice.stable_sort_by(found[:], proc(first, second: Found) -> bool {
        return first.size != second.size ? first.size > second.size : first.pattern < second.pattern
    })
    painted := make([]Span, len(found), context.temp_allocator)
    for each, index in found {
        painted[index] = each.span
    }
    return painted
}

// The base16 styling guide's roles, by the capture's name up to its first period. A name with
// none draws as text.
@(private = "file")
capture_slot :: proc(name: string) -> (slot: int, ok: bool) {
    switch name {
    case "string.escape", "string.regexp", "string.special":
        return 0xC, true
    }
    base := name
    if period := strings.index_byte(name, '.'); period >= 0 {
        base = name[:period]
    }
    switch base {
    case "comment":
        return 0x3, true
    case "keyword", "conditional", "repeat", "include", "exception", "storage":
        return 0xE, true
    case "string", "character":
        return 0xB, true
    case "escape":
        return 0xC, true
    case "number", "float", "boolean", "constant":
        return 0x9, true
    case "type", "constructor", "namespace", "module", "attribute":
        return 0xA, true
    case "function", "method":
        return 0xD, true
    case "tag", "label":
        return 0x8, true
    }
    return
}

// Each pattern's tests. A directive (#set! ...), a test not known here, and a pattern that does
// not compile are left out: a token is never hidden by a test that cannot be judged.
@(private = "file")
predicates_read :: proc(query: ts.Query, allocator: mem.Allocator) -> [][]Predicate {
    patterns := make([][]Predicate, ts.query_pattern_count(query), allocator)
    for &pattern, index in patterns {
        steps := ts.query_predicates_for_pattern(query, u32(index))
        read := make([dynamic]Predicate, allocator)
        first := 0
        for step, last in steps {
            if step.type != .Done {
                continue
            }
            if predicate, known := predicate_read(query, steps[first:last], allocator); known {
                append(&read, predicate)
            }
            first = last + 1
        }
        pattern = read[:]
    }
    return patterns
}

// From its steps: the test's name, then its captures and strings.
@(private = "file")
predicate_read :: proc(query: ts.Query, steps: []ts.Query_Predicate_Step, allocator: mem.Allocator) -> (predicate: Predicate, ok: bool) {
    if len(steps) < 2 || steps[0].type != .String || steps[1].type != .Capture {
        return
    }
    name := ts.query_string_value_for_id(query, steps[0].value_id)
    if !strings.has_suffix(name, "?") {
        return
    }
    name = name[:len(name) - 1]
    if strings.has_prefix(name, "not-") {
        predicate.negated, name = true, name[len("not-"):]
    }
    predicate.capture = steps[1].value_id
    texts := make([dynamic]string, allocator)
    other: Maybe(u32)
    for step in steps[2:] {
        #partial switch step.type {
        case .Capture:
            other = step.value_id
        case .String:
            append(&texts, ts.query_string_value_for_id(query, step.value_id))
        }
    }
    switch name {
    case "eq":
        if capture, given := other.?; given {
            predicate.test = Equal_Capture(capture)
        } else if len(texts) == 1 {
            predicate.test = Equal_Text(texts[0])
        } else {
            return
        }
    case "any-of":
        predicate.test = Any_Of(texts[:])
    case "match", "lua-match":
        if len(texts) != 1 {
            return
        }
        pattern, problem := regex.create(texts[0], {}, allocator)
        if problem != nil {
            return
        }
        predicate.test = Match(pattern)
    case "has-parent":
        predicate.test = Has_Parent(texts[:])
    case:
        return
    }
    return predicate, true
}

@(private = "file")
predicates_hold :: proc(highlighter: ^Highlighter, match: ts.Query_Match) -> bool {
    for predicate in highlighter.predicates[match.pattern_index] {
        node := capture_node(match, predicate.capture) or_continue
        text := node_text(highlighter, node)
        held: bool
        switch test in predicate.test {
        case Equal_Text:
            held = text == string(test)
        case Equal_Capture:
            other := capture_node(match, u32(test)) or_continue
            held = text == node_text(highlighter, other)
        case Any_Of:
            held = slice.contains(([]string)(test), text)
        case Match:
            context.allocator = context.temp_allocator
            _, held = regex.match(regex.Regular_Expression(test), text)
        case Has_Parent:
            held = parent_of_type(node, ([]string)(test))
        }
        if held == predicate.negated {
            return false
        }
    }
    return true
}

@(private = "file")
capture_node :: proc(match: ts.Query_Match, capture: u32) -> (node: ts.Node, ok: bool) {
    for index in 0 ..< int(match.capture_count) {
        if match.captures[index].index == capture {
            return match.captures[index].node, true
        }
    }
    return
}

@(private = "file")
node_text :: proc(highlighter: ^Highlighter, node: ts.Node) -> string {
    return highlighter.source[ts.node_start_byte(node):ts.node_end_byte(node)]
}

@(private = "file")
parent_of_type :: proc(node: ts.Node, types: []string) -> bool {
    for parent := ts.node_parent(node); !ts.node_is_null(parent); parent = ts.node_parent(parent) {
        if slice.contains(types, string(ts.node_type(parent))) {
            return true
        }
    }
    return false
}
