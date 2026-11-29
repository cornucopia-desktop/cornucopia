// helix-lsp's language servers, on a worker thread of their own (rust-util-deps). A served
// document's changes reach its servers at each sync, in order.
package helix

import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Language_Servers :: struct {}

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
