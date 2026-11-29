// hatchzip's archive listing and extraction, through rust-util-deps (built by build.sh). Copied
// from oter's.
package hz

import "core:mem"
import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Error :: enum i32 {
    None           = 0,
    Failed         = 1,  // for a listing: not an archive
    Password       = 2,
    Wrong_Password = 3,
}

State :: enum i32 {
    Progress = 0,
    Done     = 1,
    Skipped  = 2,
}

// Called on the extracting thread: pick index is at percent by bytes, or done, or skipped.
Report :: proc "c" (data: rawptr, index: uint, percent: u8, state: State)

Item :: struct {
    path:         string,
    size:         u64,  // bytes, once extracted
    is_directory: bool,
}

@(private)
C_Item :: struct {
    path:         cstring,
    size:         u64,
    is_directory: bool,
}

@(private)
C_List :: struct {
    items: [^]C_Item,
    count: uint,
}

@(private, default_calling_convention = "c")
foreign rust_util_deps {
    hz_list :: proc(path, password: cstring, out: ^C_List) -> Error ---
    hz_free :: proc(list: ^C_List) ---
    hz_extract :: proc(archive, password: cstring, picks: [^]cstring, count: uint, destination: cstring, report: Report, data: rawptr, problem: ^cstring) -> Error ---
    hz_free_str :: proc(text: cstring) ---
}

// Every item of the archive at path, paths as stored. Read-only.
// (hole archive-codecs :tags pearuser :sev gap) hatchzip-core reads zip, 7z, tar and tar.gz only; the config's xz, txz, bz2 and zst open as "not an archive".
list :: proc(path: string, allocator := context.allocator) -> (items: []Item, problem: Error) {
    return list_c(path, nil, allocator)
}

list_with_password :: proc(path, password: string, allocator := context.allocator) -> (items: []Item, problem: Error) {
    password_c := strings.clone_to_cstring(password, context.temp_allocator)
    defer mem.zero_explicit(rawptr(password_c), len(password))
    return list_c(path, password_c, allocator)
}

// password is nil for none.
@(private)
list_c :: proc(path: string, password: cstring, allocator := context.allocator) -> (items: []Item, problem: Error) {
    list: C_List
    if problem = hz_list(strings.clone_to_cstring(path, context.temp_allocator), password, &list); problem != .None {
        return
    }
    defer hz_free(&list)
    items = make([]Item, list.count, allocator)
    for &item, index in items {
        stored := list.items[index]
        item = {strings.clone_from_cstring(stored.path, allocator), stored.size, stored.is_directory}
    }
    return
}

items_clone :: proc(items: []Item, allocator := context.allocator) -> []Item {
    cloned := make([]Item, len(items), allocator)
    for item, index in items {
        cloned[index] = {strings.clone(item.path, allocator), item.size, item.is_directory}
    }
    return cloned
}

items_delete :: proc(items: []Item, allocator := context.allocator) {
    for item in items {
        delete(item.path, allocator)
    }
    delete(items, allocator)
}

// Each of picks (paths inside the archive, a file or a folder's tree) to destination/<its name>.
// One already there is skipped. message is temp-allocated.
extract :: proc(archive: string, picks: []string, destination: string, report: Report, data: rawptr) -> (problem: Error, message: string) {
    return extract_c(archive, nil, picks, destination, report, data)
}

extract_with_password :: proc(archive, password: string, picks: []string, destination: string, report: Report, data: rawptr) -> (problem: Error, message: string) {
    password_c := strings.clone_to_cstring(password, context.temp_allocator)
    defer mem.zero_explicit(rawptr(password_c), len(password))
    return extract_c(archive, password_c, picks, destination, report, data)
}

// password is nil for none.
@(private)
extract_c :: proc(archive: string, password: cstring, picks: []string, destination: string, report: Report, data: rawptr) -> (problem: Error, message: string) {
    picks_c := make([]cstring, len(picks), context.temp_allocator)
    for pick, index in picks {
        picks_c[index] = strings.clone_to_cstring(pick, context.temp_allocator)
    }
    message_c: cstring
    archive_c := strings.clone_to_cstring(archive, context.temp_allocator)
    destination_c := strings.clone_to_cstring(destination, context.temp_allocator)
    problem = hz_extract(archive_c, password, raw_data(picks_c), len(picks_c), destination_c, report, data, &message_c)
    if message_c != nil {
        message = strings.clone_from_cstring(message_c, context.temp_allocator)
        hz_free_str(message_c)
    }
    return
}
