package ui

import "core:strings"

// sc2's own, compiled from vendor/sc2/host/uri_list.c, whose header holds the rules.
foreign import uri_list_library "../build/libsc2ui.a"

@(private = "file", default_calling_convention = "c")
foreign uri_list_library {
    uri_list_encode :: proc(paths: [^]u8, length: uint, list: [^]u8, list_length: ^uint) -> bool ---
    uri_list_decode :: proc(list: [^]u8, length: uint, paths: [^]u8, paths_length: ^uint) -> bool ---
}

// Paths, each absolute, as a text/uri-list; empty when one is not. Temp-allocated.
uri_list_write :: proc(paths: []string) -> string {
    ended := make([dynamic]u8, context.temp_allocator)
    for path in paths {
        append(&ended, path)
        append(&ended, 0)
    }
    list := make([]u8, len(ended) * 3 + (len(ended) / 2 + 1) * 9, context.temp_allocator)  // URI_LIST_SIZE
    length: uint
    if !uri_list_encode(raw_data(ended), len(ended), raw_data(list), &length) {
        return ""
    }
    return string(list[:length])
}

// The paths of a text/uri-list whose every URI is a local file; none for any other. Temp-allocated.
uri_list_read :: proc(list: string) -> []string {
    ended := make([]u8, len(list), context.temp_allocator)
    length: uint
    if !uri_list_decode(raw_data(list), len(list), raw_data(ended), &length) {
        return nil
    }
    return ended_paths_read(string(ended[:length]))
}

// An absolute path as its file URI has it, percent-escaped. Temp-allocated.
uri_path_escape :: proc(path: string) -> string {
    return strings.trim_suffix(strings.trim_prefix(uri_list_write({path}), "file://"), "\r\n")
}

// Paths that each end in a 0, as sc2 gives them. Temp-allocated.
@(private)
ended_paths_read :: proc(ended: string) -> []string {
    paths := make([dynamic]string, context.temp_allocator)
    rest := ended
    for len(rest) > 0 {
        path, _, after := strings.partition(rest, "\x00")
        if path != "" {
            append(&paths, strings.clone(path, context.temp_allocator))
        }
        rest = after
    }
    return paths[:]
}
