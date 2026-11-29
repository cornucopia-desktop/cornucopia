// helix-lsp's language servers, on a worker thread of their own (rust-util-deps). A served
// document's changes reach its servers at each sync, in order.
package helix

import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Language_Servers :: struct {}

// In order of how bad; one a server gives none of is an error.
Severity :: enum i32 {
    Error,
    Warning,
    Information,
    Hint,
}

// Where it starts in its document, in chars, counted from 0.
Diagnostic :: struct {
    line, column: int,
    severity:     Severity,
    message:      string,
}

// A file's, open or not: its line counted from 0.
File_Diagnostic :: struct {
    path:     string,
    line:     int,
    severity: Severity,
    message:  string,
}

@(private)
C_Diagnostic :: struct {
    line, column: uint,
    severity:     Severity,
    message:      C_Text,
}

@(private)
C_File_Diagnostic :: struct {
    path:     C_Text,
    line:     uint,
    severity: Severity,
    message:  C_Text,
}

// What a completion list offers: filter is what typing is matched against.
Offer :: struct {
    label, detail, filter: string,
}

// In the servers' order; start is the char the completed word starts at.
Completion :: struct {
    start:  int,
    offers: []Offer,
}

// What a format came to.
Formatted :: struct {}  // applied as one undo step
Unformatted :: struct {}  // nothing of the text formats it
Format_Failed :: distinct string
Formatting :: union #no_nil {
    Formatted,
    Unformatted,
    Format_Failed,
}

@(private)
C_Formatting :: enum i32 {
    Formatted,
    Unformatted,
    Failed,
}

// Where a definition or a reference is: its line and column in chars, counted from 0.
Place :: struct {
    path:         string,
    line, column: int,
}

@(private)
C_Place :: struct {
    path:         C_Text,
    line, column: uint,
}

@(private)
C_Offer :: struct {
    label, detail, filter: C_Text,
}

@(private)
C_Completion :: struct {
    start:  uint,
    offers: C_Slice(C_Offer),
}

// Valid until the next call that hands out diagnostics.
@(private)
C_Slice :: struct($Item: typeid) {
    pointer: [^]Item,
    length:  uint,
}

@(private, default_calling_convention = "c")
foreign rust_util_deps {
    helix_language_servers_start :: proc(wake: proc "c" ()) -> ^Language_Servers ---
    helix_language_servers_stop :: proc(servers: ^Language_Servers) ---
    helix_language_servers_workspace :: proc(servers: ^Language_Servers, folder: cstring) ---
    helix_language_servers_open :: proc(servers: ^Language_Servers, document: ^Document, path: cstring) ---
    helix_language_servers_sync :: proc(servers: ^Language_Servers, document: ^Document) ---
    helix_language_servers_saved :: proc(servers: ^Language_Servers, document: ^Document) ---
    helix_language_servers_close :: proc(servers: ^Language_Servers, document: ^Document) ---
    helix_language_servers_message_take :: proc(servers: ^Language_Servers, message: ^cstring) -> bool ---
    helix_language_servers_diagnostics :: proc(servers: ^Language_Servers, document: ^Document) -> C_Slice(C_Diagnostic) ---
    helix_language_servers_file_diagnostics :: proc(servers: ^Language_Servers) -> C_Slice(C_File_Diagnostic) ---
    helix_language_servers_complete :: proc(servers: ^Language_Servers, document: ^Document) ---
    helix_language_servers_typed :: proc(servers: ^Language_Servers, document: ^Document, character: u32) ---
    helix_language_servers_completion_take :: proc(servers: ^Language_Servers, document: ^Document, completion: ^C_Completion) -> bool ---
    helix_language_servers_completion_accept :: proc(servers: ^Language_Servers, document: ^Document, index: uint) -> bool ---
    helix_language_servers_completion_close :: proc(servers: ^Language_Servers, document: ^Document) ---
    helix_language_servers_definition :: proc(servers: ^Language_Servers, document: ^Document) -> bool ---
    helix_language_servers_references :: proc(servers: ^Language_Servers, document: ^Document) -> bool ---
    helix_language_servers_places_take :: proc(servers: ^Language_Servers, places: ^C_Slice(C_Place)) -> bool ---
    helix_language_servers_hover :: proc(servers: ^Language_Servers, document: ^Document, at: uint) ---
    helix_language_servers_hover_take :: proc(servers: ^Language_Servers, text: ^C_Text) -> bool ---
    helix_language_servers_hover_close :: proc(servers: ^Language_Servers) ---
    helix_language_servers_format :: proc(servers: ^Language_Servers, document: ^Document, indent: Indent) -> bool ---
    helix_language_servers_format_take :: proc(servers: ^Language_Servers, document: ^Document, formatting: ^C_Formatting, problem: ^C_Text) -> bool ---
    helix_language_servers_formats_on_save :: proc(document: ^Document) -> bool ---
}

// wake is called from the worker whenever a message waits. language_servers_stop frees them.
language_servers_start :: proc(wake: proc "c" ()) -> ^Language_Servers {
    return helix_language_servers_start(wake)
}

// Every server is asked to shut down and given a second at most.
language_servers_stop :: proc(servers: ^Language_Servers) {
    helix_language_servers_stop(servers)
}

// Where a server's root is searched from, as helix searches from its working folder.
language_servers_workspace :: proc(servers: ^Language_Servers, folder: string) {
    helix_language_servers_workspace(servers, strings.clone_to_cstring(folder, context.temp_allocator))
}

// The servers languages.toml gives path's language follow document from now on; none for a
// language with none.
language_servers_open :: proc(servers: ^Language_Servers, document: ^Document, path: string) {
    helix_language_servers_open(servers, document, strings.clone_to_cstring(path, context.temp_allocator))
}

language_servers_sync :: proc(servers: ^Language_Servers, document: ^Document) {
    helix_language_servers_sync(servers, document)
}

// document's file was written with its text.
language_servers_saved :: proc(servers: ^Language_Servers, document: ^Document) {
    helix_language_servers_saved(servers, document)
}

// Before document closes.
language_servers_close :: proc(servers: ^Language_Servers, document: ^Document) {
    helix_language_servers_close(servers, document)
}

// The oldest message waiting from a server or the worker.
language_servers_message_take :: proc(servers: ^Language_Servers, allocator := context.allocator) -> (message: string, ok: bool) {
    taken: cstring
    helix_language_servers_message_take(servers, &taken) or_return
    defer helix_string_free(taken)
    return strings.clone_from_cstring(taken, allocator), true
}

// document's, in order of where they start, against its text now. Temp-allocated.
language_servers_diagnostics :: proc(servers: ^Language_Servers, document: ^Document) -> []Diagnostic {
    given := helix_language_servers_diagnostics(servers, document)
    diagnostics := make([]Diagnostic, given.length, context.temp_allocator)
    for each, index in given.pointer[:given.length] {
        diagnostics[index] = {int(each.line), int(each.column), each.severity, taken(each.message, context.temp_allocator)}
    }
    return diagnostics
}

// Every file's, by path and then line. Temp-allocated.
language_servers_file_diagnostics :: proc(servers: ^Language_Servers) -> []File_Diagnostic {
    given := helix_language_servers_file_diagnostics(servers)
    diagnostics := make([]File_Diagnostic, given.length, context.temp_allocator)
    for each, index in given.pointer[:given.length] {
        diagnostics[index] = {taken(each.path, context.temp_allocator), int(each.line), each.severity, taken(each.message, context.temp_allocator)}
    }
    return diagnostics
}

// A completion at the caret from every server of document that completes, in place of any asked
// before; language_servers_completion_take gives it.
language_servers_complete :: proc(servers: ^Language_Servers, document: ^Document) {
    helix_language_servers_complete(servers, document)
}

// character was just typed before the caret: a completion is asked for now from the servers it
// triggers, else after a pause in a word. Nothing for another character.
language_servers_typed :: proc(servers: ^Language_Servers, document: ^Document, character: rune) {
    helix_language_servers_typed(servers, document, u32(character))
}

// The list asked for last, once it came back. Allocated with allocator.
language_servers_completion_take :: proc(servers: ^Language_Servers, document: ^Document, allocator := context.allocator) -> (completion: Completion, ok: bool) {
    given: C_Completion
    helix_language_servers_completion_take(servers, document, &given) or_return
    offers := make([]Offer, given.offers.length, allocator)
    for each, index in given.offers.pointer[:given.offers.length] {
        offers[index] = {taken(each.label, allocator), taken(each.detail, allocator), taken(each.filter, allocator)}
    }
    return {int(given.start), offers}, true
}

// The taken list's offer at index goes into the text as one undo step, and the list closes. false,
// and nothing changes, with no list taken.
language_servers_completion_accept :: proc(servers: ^Language_Servers, document: ^Document, index: int) -> bool {
    return helix_language_servers_completion_accept(servers, document, uint(index))
}

// Its list goes, and any completion asked for is not waited on.
language_servers_completion_close :: proc(servers: ^Language_Servers, document: ^Document) {
    helix_language_servers_completion_close(servers, document)
}

// The definitions of the name at document's caret, in place of any places asked before;
// language_servers_places_take gives them. false for a document no server follows.
language_servers_definition :: proc(servers: ^Language_Servers, document: ^Document) -> bool {
    return helix_language_servers_definition(servers, document)
}

// Its references, its declaration with them, as language_servers_definition.
language_servers_references :: proc(servers: ^Language_Servers, document: ^Document) -> bool {
    return helix_language_servers_references(servers, document)
}

// The places asked for last, once they came: none when no server found any. Temp-allocated.
language_servers_places_take :: proc(servers: ^Language_Servers) -> (places: []Place, ok: bool) {
    given: C_Slice(C_Place)
    helix_language_servers_places_take(servers, &given) or_return
    places = make([]Place, given.length, context.temp_allocator)
    for each, index in given.pointer[:given.length] {
        places[index] = {taken(each.path, context.temp_allocator), int(each.line), int(each.column)}
    }
    return places, true
}

// What document's servers say of the name at char at, asked for after a pause, in place of any
// hover asked before; language_servers_hover_take gives it.
language_servers_hover :: proc(servers: ^Language_Servers, document: ^Document, at: int) {
    helix_language_servers_hover(servers, document, uint(at))
}

// The hover asked for last, once it came with something to show. Allocated with allocator.
language_servers_hover_take :: proc(servers: ^Language_Servers, allocator := context.allocator) -> (said: string, ok: bool) {
    given: C_Text
    helix_language_servers_hover_take(servers, &given) or_return
    return taken(given, allocator), true
}

// The hover asked for is not waited on.
language_servers_hover_close :: proc(servers: ^Language_Servers) {
    helix_language_servers_hover_close(servers)
}

// document is formatted, in place of any format asked before: by languages.toml's formatter when
// it gives one that is installed, else by its servers, with indent's unit when it has none of its
// own; language_servers_format_take applies it. false for a document no server follows.
language_servers_format :: proc(servers: ^Language_Servers, document: ^Document, indent: Indent) -> bool {
    return helix_language_servers_format(servers, document, indent)
}

// The format asked for last, once it came; a Format_Failed is allocated with allocator.
language_servers_format_take :: proc(servers: ^Language_Servers, document: ^Document, allocator := context.allocator) -> (formatting: Formatting, ok: bool) {
    kind: C_Formatting
    problem: C_Text
    helix_language_servers_format_take(servers, document, &kind, &problem) or_return
    switch kind {
    case .Formatted:
        return Formatted{}, true
    case .Unformatted:
        return Unformatted{}, true
    case .Failed:
    }
    return Format_Failed(taken(problem, allocator)), true
}

// Whether languages.toml's auto-format asks for document to be formatted as it is saved.
language_servers_formats_on_save :: proc(document: ^Document) -> bool {
    return helix_language_servers_formats_on_save(document)
}
