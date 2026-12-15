// helix-core's rope, selection, motions, transactions, history and syntax, through rust-util-deps
// (built by build.sh). Positions are chars; the caret sits between them.
package helix

import "core:slice"
import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Document :: struct {}

Range :: struct {
    anchor, head: uint,
}

Motion :: enum i32 {
    Character_Left,
    Character_Right,
    Line_Up,
    Line_Down,
    Word_Start_Previous,
    Word_Start_Next,
    Word_End_Next,
    Paragraph_Previous,
    Paragraph_Next,
    Line_Start,
    Line_First_Non_Whitespace,
    Line_End,
    Document_Start,
    Document_End,
}

// The indent unit for a text that has no indent of its own yet.
Indent :: enum i32 {
    Language,  // its language's, else a tab: helix's
    Tabs,
    Spaces,  // TAB_CELLS of them
}

TAB_CELLS :: 4  // the columns a tab takes, as helix_document.rs's TAB_WIDTH

Line_Direction :: enum i32 {
    Up,
    Down,
}

// A step through the syntax tree from each range.
Syntax_Step :: enum i32 {
    Expand,
    Shrink,
    Next_Sibling,
    Previous_Sibling,
}

// helix's textobjects; Pair is the closest brackets or quotes.
Object :: enum i32 {
    Function,
    Class,
    Parameter,
    Comment,
    Test,
    Entry,
    Xml_Element,
    Pair,
}

Object_Part :: enum i32 {
    Inside,
    Around,
}

Selecting :: enum i32 {
    Changed,
    Unchanged,
    No_Syntax,
}

// Chars [from, to) in a base16 slot.
Span :: struct {
    from, to: uint,
    slot:     u8,
}

// Valid until the next call that hands out text.
@(private)
C_Text :: struct {
    pointer: [^]u8,
    length:  uint,
}

// Valid until the next call that finds.
@(private)
C_Ranges :: struct {
    pointer: [^]Range,
    length:  uint,
}

// A span a document's edits stay in, while it has fields; chars, end past the last. The caret may
// rest on one that takes no edits. A one-line field takes no line break.
Field :: struct {
    start, end:  uint,
    takes_edits: bool,
    one_line:    bool,
}

@(private = "file")
C_Fields :: struct {
    pointer: [^]Field,
    length:  uint,
}

// Valid until the next call that hands out spans.
@(private)
C_Spans :: struct {
    pointer: [^]Span,
    length:  uint,
}

@(private, default_calling_convention = "c")
foreign rust_util_deps {
    helix_document_open :: proc(text: [^]u8, length: uint) -> ^Document ---
    helix_document_close :: proc(document: ^Document) ---
    helix_document_text :: proc(document: ^Document) -> C_Text ---
    helix_document_line_ending :: proc(document: ^Document) -> C_Text ---
    helix_document_char_count :: proc(document: ^Document) -> uint ---
    helix_document_line_count :: proc(document: ^Document) -> uint ---
    helix_document_line :: proc(document: ^Document, line: uint) -> C_Text ---
    helix_document_line_start :: proc(document: ^Document, line: uint) -> uint ---
    helix_document_line_of :: proc(document: ^Document, position: uint) -> uint ---
    helix_document_range_count :: proc(document: ^Document) -> uint ---
    helix_document_range :: proc(document: ^Document, index: uint) -> Range ---
    helix_document_primary :: proc(document: ^Document) -> uint ---
    helix_document_selected_text :: proc(document: ^Document) -> C_Text ---
    helix_document_select :: proc(document: ^Document, anchor, head: uint) ---
    helix_document_select_all :: proc(document: ^Document) ---
    helix_document_select_ranges :: proc(document: ^Document, ranges: [^]Range, count, primary: uint) ---
    helix_document_find :: proc(document: ^Document, query: [^]u8, length: uint) -> C_Ranges ---
    helix_document_fields_set :: proc(document: ^Document, fields: [^]Field, count: uint) ---
    helix_document_fields :: proc(document: ^Document) -> C_Fields ---
    helix_document_select_word :: proc(document: ^Document, position: uint) ---
    helix_document_syntax_step :: proc(document: ^Document, step: Syntax_Step) -> Selecting ---
    helix_document_select_object :: proc(document: ^Document, object: Object, part: Object_Part) -> Selecting ---
    helix_document_move :: proc(document: ^Document, motion: Motion, count: uint) ---
    helix_document_extend :: proc(document: ^Document, motion: Motion, count: uint) ---
    helix_document_insert :: proc(document: ^Document, text: [^]u8, length: uint) ---
    helix_document_delete :: proc(document: ^Document, motion: Motion, count: uint) -> bool ---
    helix_document_comment_toggle :: proc(document: ^Document) ---
    helix_document_insert_indent :: proc(document: ^Document, indent: Indent) ---
    helix_document_replace_diffed :: proc(document: ^Document, text: [^]u8, length: uint) ---
    helix_document_indent :: proc(document: ^Document, indent: Indent) ---
    helix_document_dedent :: proc(document: ^Document, indent: Indent) ---
    helix_document_lines_move :: proc(document: ^Document, direction: Line_Direction) -> bool ---
    helix_document_lines_duplicate :: proc(document: ^Document, direction: Line_Direction) ---
    helix_document_commit :: proc(document: ^Document) -> bool ---
    helix_document_saved :: proc(document: ^Document) ---
    helix_document_modified :: proc(document: ^Document) -> bool ---
    helix_document_undo :: proc(document: ^Document) -> bool ---
    helix_document_redo :: proc(document: ^Document) -> bool ---
    helix_document_replace_whole :: proc(document: ^Document, text: [^]u8, length: uint) ---
    helix_document_syntax_start :: proc(document: ^Document, language: cstring, problem: ^cstring) -> bool ---
    helix_document_syntax_language :: proc(document: ^Document, language: ^C_Text) -> bool ---
    helix_document_spans :: proc(document: ^Document, first, last: uint) -> C_Spans ---
}

@(private)
taken :: proc(text: C_Text, allocator := context.allocator) -> string {
    return strings.clone(string(text.pointer[:text.length]), allocator)
}

// The caret at the start. close frees it.
open :: proc(text: string) -> ^Document {
    return helix_document_open(raw_data(text), uint(len(text)))
}

close :: proc(document: ^Document) {
    helix_document_close(document)
}

text :: proc(document: ^Document, allocator := context.allocator) -> string {
    return taken(helix_document_text(document), allocator)
}

// The one the text uses most near its start; the system's for a text with none. Temp-allocated.
line_ending :: proc(document: ^Document) -> string {
    return taken(helix_document_line_ending(document), context.temp_allocator)
}

char_count :: proc(document: ^Document) -> int {
    return int(helix_document_char_count(document))
}

// One more than the line endings: a text ending in one has an empty last line.
line_count :: proc(document: ^Document) -> int {
    return int(helix_document_line_count(document))
}

// Without its line ending. Temp-allocated.
line :: proc(document: ^Document, line: int) -> string {
    return taken(helix_document_line(document, uint(line)), context.temp_allocator)
}

// The char the line starts at.
line_start :: proc(document: ^Document, line: int) -> int {
    return int(helix_document_line_start(document, uint(line)))
}

// The line a char is on; the last line past the end.
line_of :: proc(document: ^Document, position: int) -> int {
    return int(helix_document_line_of(document, uint(position)))
}

// Ranges are sorted and apart; primary is the one the view follows.
range_count :: proc(document: ^Document) -> int {
    return int(helix_document_range_count(document))
}

range :: proc(document: ^Document, index: int) -> Range {
    return helix_document_range(document, uint(index))
}

primary :: proc(document: ^Document) -> int {
    return int(helix_document_primary(document))
}

// The ranges' text, joined by newlines.
selected_text :: proc(document: ^Document, allocator := context.allocator) -> string {
    return taken(helix_document_selected_text(document), allocator)
}

// One range, both ends held inside the text.
select :: proc(document: ^Document, anchor, head: int) {
    helix_document_select(document, uint(anchor), uint(head))
}

select_all :: proc(document: ^Document) {
    helix_document_select_all(document)
}

// ranges in place of the selection, ends held inside the text; ranges that touch merge. None is
// a caller's mistake.
select_ranges :: proc(document: ^Document, ranges: []Range, primary: int) {
    assert(len(ranges) > 0 && primary >= 0 && primary < len(ranges))
    helix_document_select_ranges(document, raw_data(ranges), uint(len(ranges)), uint(primary))
}

// Edits stay in fields from now on, the caret on them; none, the whole text takes edits again.
// Replacing the whole text drops them.
fields_set :: proc(document: ^Document, fields: []Field) {
    helix_document_fields_set(document, raw_data(fields), uint(len(fields)))
}

// The fields where the edits since they were set left them. Temp-allocated.
fields :: proc(document: ^Document) -> []Field {
    given := helix_document_fields(document)
    return slice.clone(given.pointer[:given.length], context.temp_allocator)
}

// Where query is, in order, as its exact text; case is ignored when query has no capital. Each
// range's anchor is its start. Temp-allocated.
find :: proc(document: ^Document, query: string) -> []Range {
    given := helix_document_find(document, raw_data(query), uint(len(query)))
    return slice.clone(given.pointer[:given.length], context.temp_allocator)
}

// The word the char at position is in.
select_word :: proc(document: ^Document, position: int) {
    helix_document_select_word(document, uint(position))
}

// Each range takes a step through the syntax tree. A shrink goes back to the selection before the
// last expand while it still holds it.
syntax_step :: proc(document: ^Document, step: Syntax_Step) -> Selecting {
    return helix_document_syntax_step(document, step)
}

// Each range becomes the part of the object at its head. Only Pair needs no syntax.
select_object :: proc(document: ^Document, object: Object, part: Object_Part) -> Selecting {
    return helix_document_select_object(document, object, part)
}

// Each range becomes a caret where motion takes its head.
move :: proc(document: ^Document, motion: Motion, count := 1) {
    helix_document_move(document, motion, uint(count))
}

// Each range's head goes where motion takes it; its anchor stays.
extend :: proc(document: ^Document, motion: Motion, count := 1) {
    helix_document_extend(document, motion, uint(count))
}

// text replaces each range, a caret after it.
insert :: proc(document: ^Document, text: string) {
    helix_document_insert(document, raw_data(text), uint(len(text)))
}

// Each range's text goes; a caret's, the text up to where motion takes it. false when nothing
// went.
delete :: proc(document: ^Document, motion: Motion, count := 1) -> bool {
    return helix_document_delete(document, motion, uint(count))
}

// The lines the ranges are on are commented, or uncommented when they all are, by the tokens of
// the language at the primary caret.
comment_toggle :: proc(document: ^Document) {
    helix_document_comment_toggle(document)
}

// An indent unit in place of each range; spaces fill only to the next stop. The unit is the one
// the text already uses, else indent's; likewise for indent_lines and dedent_lines.
insert_indent :: proc(document: ^Document, indent: Indent) {
    helix_document_insert_indent(document, indent)
}

// Each non-blank line the ranges are on gets one more indent unit.
indent_lines :: proc(document: ^Document, indent: Indent) {
    helix_document_indent(document, indent)
}

// Each line the ranges are on loses up to one indent unit.
dedent_lines :: proc(document: ^Document, indent: Indent) {
    helix_document_dedent(document, indent)
}

// Each block of lines the ranges are on swaps with the line beyond it, the ranges going along.
// false, and nothing moves, when a block is at the text's end.
lines_move :: proc(document: ^Document, direction: Line_Direction) -> bool {
    return helix_document_lines_move(document, direction)
}

// Each block of lines the ranges are on is copied beside itself. The ranges go onto the copy
// below; up, they stay on the copy above.
lines_duplicate :: proc(document: ^Document, direction: Line_Direction) {
    helix_document_lines_duplicate(document, direction)
}

// The edits since the last commit become one undo step. false when there were none.
commit :: proc(document: ^Document) -> bool {
    return helix_document_commit(document)
}

// Commits, then steps back one. false at the oldest.
undo :: proc(document: ^Document) -> bool {
    return helix_document_undo(document)
}

// Commits; the text as it is now counts as saved.
saved :: proc(document: ^Document) {
    helix_document_saved(document)
}

// Whether it changed since it was opened or saved; an undo back to that is unchanged.
modified :: proc(document: ^Document) -> bool {
    return helix_document_modified(document)
}

// Commits, then steps forward one. false at the newest.
redo :: proc(document: ^Document) -> bool {
    return helix_document_redo(document)
}

// The text becomes text, the caret at the start, counted as saved; undo starts over. A syntax
// starts again over it, and goes when it cannot.
replace_whole :: proc(document: ^Document, text: string) {
    helix_document_replace_whole(document, raw_data(text), uint(len(text)))
}

// The text becomes text as one undo step, changed only where a diff finds it differs, so the
// selection keeps its place.
replace_diffed :: proc(document: ^Document, text: string) {
    helix_document_replace_diffed(document, raw_data(text), uint(len(text)))
}

// Parsed as the language named, in place of any syntax before; that one is gone either way.
// Temp-allocated.
syntax_start :: proc(document: ^Document, language: string) -> (problem: string, ok: bool) {
    said: cstring
    if helix_document_syntax_start(document, strings.clone_to_cstring(language, context.temp_allocator), &said) {
        return "", true
    }
    return string_taken(said), false
}

// The language its syntax is of; none when it has no syntax. Temp-allocated.
syntax_language :: proc(document: ^Document) -> (language: string, ok: bool) {
    name: C_Text
    if !helix_document_syntax_language(document, &name) {
        return
    }
    return taken(name, context.temp_allocator), true
}

// The colored spans over lines [first, last), in order and apart. Temp-allocated.
spans :: proc(document: ^Document, first, last: int) -> []Span {
    given := helix_document_spans(document, uint(first), uint(last))
    return slice.clone(given.pointer[:given.length], context.temp_allocator)
}
