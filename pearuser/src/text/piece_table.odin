package text

import "core:slice"

// The bytes under a Document, from slopd: an ordered list of pieces, each naming a span of one
// block that is never changed once written. Reading walks the pieces and editing splices the
// list, so nothing written is ever copied or moved.
//
// Block 0 is the file as loaded; every later block is an append chunk.
//
// Held by every operation: pieces in document order, none empty, document_offset the running
// total; line_starts ascending, starting at 0, never empty; size the sum of the piece lengths.
Piece_Table :: struct {
    blocks:       [dynamic][]u8,  // owned
    pieces:       [dynamic]Piece,
    line_starts:  [dynamic]int,
    size:         int,
    append_block: Maybe(int),  // the chunk appends go into, once there is one
    append_used:  int,         // bytes of it written
}

// [offset, offset + length) of blocks[block], at [document_offset, document_offset + length) of
// the document.
Piece :: struct {
    block, offset, length, document_offset: int,
}

// Typing allocates about once a session. One append larger than this gets a block of its own, so
// one append is always one piece.
APPEND_CHUNK :: 64 * 1024

table_init :: proc(table: ^Piece_Table) {
    append(&table.line_starts, 0)  // the empty document is one empty line
}

table_destroy :: proc(table: ^Piece_Table) {
    for block in table.blocks {
        delete(block)
    }
    delete(table.blocks)
    delete(table.pieces)
    delete(table.line_starts)
    table^ = {}
}

// source is cloned into block 0 and every earlier block is dropped.
table_load :: proc(table: ^Piece_Table, source: []u8) {
    for block in table.blocks {
        delete(block)
    }
    clear(&table.blocks)
    clear(&table.pieces)
    clear(&table.line_starts)
    table.append_block, table.append_used, table.size = nil, 0, len(source)
    append(&table.blocks, slice.clone(source))
    if len(source) > 0 {
        append(&table.pieces, Piece{0, 0, len(source), 0})
    }
    append(&table.line_starts, 0)
    for character, index in source {
        if character == '\n' {
            append(&table.line_starts, index + 1)
        }
    }
}

table_line_count :: proc(table: ^Piece_Table) -> int {
    return len(table.line_starts)
}

// Without the newline.
table_line_range :: proc(table: ^Piece_Table, line: int) -> (start, end: int) {
    start = table.line_starts[line]
    if line + 1 < len(table.line_starts) {
        return start, table.line_starts[line + 1] - 1
    }
    return start, table.size
}

table_line_length :: proc(table: ^Piece_Table, line: int) -> int {
    start, end := table_line_range(table, line)
    return end - start
}

// The last line starting at or before offset.
table_line_at :: proc(table: ^Piece_Table, offset: int) -> int {
    low, high := 0, len(table.line_starts)
    for low < high {
        middle := (low + high) / 2
        if table.line_starts[middle] <= offset {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return max(0, low - 1)
}

// As much of the document from offset as one piece holds. Borrowed until the next edit.
table_span :: proc(table: ^Piece_Table, offset: int) -> []u8 {
    index, found := piece_at(table.pieces[:], offset)
    if !found {
        return nil
    }
    piece := table.pieces[index]
    return table.blocks[piece.block][piece.offset + offset - piece.document_offset:piece.offset + piece.length]
}

// The one read that copies.
table_read :: proc(table: ^Piece_Table, start, end: int, allocator := context.allocator) -> []u8 {
    first := clamp(start, 0, table.size)
    last := clamp(end, first, table.size)
    read := make([]u8, last - first, allocator)
    filled := 0
    for filled < len(read) {
        span := table_span(table, first + filled)
        if len(span) == 0 {
            break
        }
        filled += copy(read[filled:], span)
    }
    return read
}

// Borrowed from its block when one piece holds the line, else copied into allocator. Dead after
// the next edit.
table_line :: proc(table: ^Piece_Table, line: int, allocator := context.allocator) -> []u8 {
    start, end := table_line_range(table, line)
    if end <= start {
        return nil
    }
    if span := table_span(table, start); len(span) >= end - start {
        return span[:end - start]
    }
    return table_read(table, start, end, allocator)
}

// The one change. Typing at the end of the piece that ends the append chunk extends it, rather
// than adding a piece per key.
table_splice :: proc(table: ^Piece_Table, start, end: int, text: []u8) {
    first := clamp(start, 0, table.size)
    last := clamp(end, first, table.size)
    if first == last && len(text) == 0 {
        return
    }
    shift := len(text) - (last - first)
    lines_splice(table, first, last, text, shift)
    if first == last && append_extend(table, first, text) {
        table.size += shift
        return
    }
    // Cut at both ends so the replaced run is whole pieces, then put the new text in its place.
    at := split_at(table, first)
    removed_end := split_at(table, last)
    remove_range(&table.pieces, at, removed_end)
    if len(text) > 0 {
        block, offset := chunk_append(table, text)
        inject_at(&table.pieces, at, Piece{block, offset, len(text), first})
        at += 1
    }
    table.size += shift
    for index in at ..< len(table.pieces) {
        table.pieces[index].document_offset += shift
    }
}

// Binary search on document_offset; not found at or past the end.
@(private = "file")
piece_at :: proc(pieces: []Piece, offset: int) -> (index: int, found: bool) {
    low, high := 0, len(pieces)
    for low < high {
        middle := (low + high) / 2
        if pieces[middle].document_offset + pieces[middle].length <= offset {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return low, low < len(pieces)
}

// The index of the piece starting at offset; len(pieces) at the end of the document.
@(private = "file")
split_at :: proc(table: ^Piece_Table, offset: int) -> int {
    index, found := piece_at(table.pieces[:], offset)
    if !found {
        return len(table.pieces)
    }
    piece := table.pieces[index]
    if piece.document_offset == offset {
        return index
    }
    cut := offset - piece.document_offset
    table.pieces[index].length = cut
    inject_at(&table.pieces, index + 1, Piece{piece.block, piece.offset + cut, piece.length - cut, offset})
    return index + 1
}

// Extends the piece ending at at, when its bytes also end where the append chunk is written to.
@(private = "file")
append_extend :: proc(table: ^Piece_Table, at: int, text: []u8) -> bool {
    block, has_block := table.append_block.?
    if at == 0 || !has_block {
        return false
    }
    index, found := piece_at(table.pieces[:], at - 1)
    if !found {
        return false
    }
    piece := &table.pieces[index]
    if piece.document_offset + piece.length != at || piece.block != block || piece.offset + piece.length != table.append_used {
        return false
    }
    if table.append_used + len(text) > len(table.blocks[block]) {
        return false
    }
    copy(table.blocks[block][table.append_used:], text)
    table.append_used += len(text)
    piece.length += len(text)
    for later in index + 1 ..< len(table.pieces) {
        table.pieces[later].document_offset += len(text)
    }
    return true
}

// A chunk is never grown or moved once written, so text that does not fit opens a new one.
@(private = "file")
chunk_append :: proc(table: ^Piece_Table, text: []u8) -> (block, offset: int) {
    current, has_block := table.append_block.?
    if !has_block || table.append_used + len(text) > len(table.blocks[current]) {
        append(&table.blocks, make([]u8, max(APPEND_CHUNK, len(text))))
        current = len(table.blocks) - 1
        table.append_block, table.append_used = current, 0
    }
    offset = table.append_used
    copy(table.blocks[current][offset:], text)
    table.append_used += len(text)
    return current, offset
}

// Only the lines the replacement spans are rebuilt; every start after shifts. Called before the
// pieces move, while first and last still name the old document.
@(private = "file")
lines_splice :: proc(table: ^Piece_Table, first, last: int, text: []u8, shift: int) {
    first_line := table_line_at(table, first)
    last_line := table_line_at(table, last)
    starts := make([dynamic]int, 0, 8, context.temp_allocator)
    for character, index in text {
        if character == '\n' {
            append(&starts, first + index + 1)
        }
    }
    for line in last_line + 1 ..< len(table.line_starts) {
        table.line_starts[line] += shift
    }
    remove_range(&table.line_starts, first_line + 1, last_line + 1)
    inject_at(&table.line_starts, first_line + 1, ..starts[:])
}
