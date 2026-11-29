// helix-core's rope, selection, motions, transactions and history, through rust-util-deps (built
// by build.sh). Positions are chars; the caret sits between them.
package helix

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

// Valid until the next call that hands out text.
@(private)
C_Text :: struct {
    pointer: [^]u8,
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
    helix_document_select_word :: proc(document: ^Document, position: uint) ---
    helix_document_move :: proc(document: ^Document, motion: Motion, count: uint) ---
    helix_document_extend :: proc(document: ^Document, motion: Motion, count: uint) ---
    helix_document_insert :: proc(document: ^Document, text: [^]u8, length: uint) ---
    helix_document_delete :: proc(document: ^Document, motion: Motion) -> bool ---
    helix_document_commit :: proc(document: ^Document) -> bool ---
    helix_document_undo :: proc(document: ^Document) -> bool ---
    helix_document_redo :: proc(document: ^Document) -> bool ---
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

// The word the char at position is in.
select_word :: proc(document: ^Document, position: int) {
    helix_document_select_word(document, uint(position))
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
delete :: proc(document: ^Document, motion: Motion) -> bool {
    return helix_document_delete(document, motion)
}

// The edits since the last commit become one undo step. false when there were none.
commit :: proc(document: ^Document) -> bool {
    return helix_document_commit(document)
}

// Commits, then steps back one. false at the oldest.
undo :: proc(document: ^Document) -> bool {
    return helix_document_undo(document)
}

// Commits, then steps forward one. false at the newest.
redo :: proc(document: ^Document) -> bool {
    return helix_document_redo(document)
}
