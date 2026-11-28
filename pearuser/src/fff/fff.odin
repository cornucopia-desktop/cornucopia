// fff's index of one folder, through rust-util-deps: fuzzy search ranked by frecency, with git
// status. It scans and watches on threads of its own.
package fff

import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Finder :: distinct rawptr

// A line grep found: its file's path under the indexed folder, its number from 1, its text, and
// the bytes of text the query matched.
Grep_Match :: struct {
    path:                   string,
    number:                 int,
    text:                   string,
    match_start, match_end: int,
}

// A file or folder found, its path under the indexed folder.
Found :: struct {
    path:       string,
    git_status: string,  // "clean", "modified", "untracked" and so on
}

@(private)
CREATE_OPTIONS_VERSION :: 2

@(private)
Create_Options :: struct {
    version:                    u32,
    base_path:                  cstring,
    frecency_db_path:           cstring,
    history_db_path:            cstring,
    enable_mmap_cache:          bool,
    enable_content_indexing:    bool,
    watch:                      bool,
    ai_mode:                    bool,
    log_file_path:              cstring,
    log_level:                  cstring,
    cache_budget_max_files:     u64,
    cache_budget_max_bytes:     u64,
    cache_budget_max_file_size: u64,
    enable_fs_root_scanning:    bool,
    enable_home_dir_scanning:   bool,
    follow_symlinks:            bool,
}

@(private)
C_Result :: struct {
    success:   bool,
    error:     cstring,
    handle:    rawptr,
    int_value: i64,
}

@(private, default_calling_convention = "c")
foreign rust_util_deps {
    fff_create_instance_with :: proc(options: ^Create_Options) -> ^C_Result ---
    fff_destroy :: proc(finder: Finder) ---
    fff_restart_index :: proc(finder: Finder, folder: cstring) -> ^C_Result ---
    fff_is_scanning :: proc(finder: Finder) -> bool ---
    fff_search :: proc(finder: Finder, query, current_file: cstring, max_threads, page_index, page_size: u32, combo_boost_multiplier: i32, min_combo_count: u32) -> ^C_Result ---
    fff_search_directories :: proc(finder: Finder, query, current_file: cstring, max_threads, page_index, page_size: u32) -> ^C_Result ---
    fff_track_query :: proc(finder: Finder, query, file_path: cstring) -> ^C_Result ---
    fff_free_result :: proc(result: ^C_Result) ---
    fff_free_search_result :: proc(found: rawptr) ---
    fff_search_result_get_count :: proc(found: rawptr) -> u32 ---
    fff_search_result_get_item :: proc(found: rawptr, index: u32) -> rawptr ---
    fff_file_item_get_relative_path :: proc(item: rawptr) -> cstring ---
    fff_file_item_get_git_status :: proc(item: rawptr) -> cstring ---
    fff_free_dir_search_result :: proc(found: ^C_Folders) ---
    fff_live_grep_ex :: proc(finder: Finder, query: cstring, mode: u8, max_file_size: u64, max_matches_per_file: u32, smart_case: bool, file_offset, page_limit: u32, time_budget_ms: u64, enforce_time_budget: bool, before_context, after_context: u32, classify_definitions: bool) -> ^C_Result ---
    fff_free_grep_result :: proc(found: rawptr) ---
    fff_grep_result_get_count :: proc(found: rawptr) -> u32 ---
    fff_grep_result_get_next_file_offset :: proc(found: rawptr) -> u32 ---
    fff_grep_result_get_match :: proc(found: rawptr, index: u32) -> rawptr ---
    fff_grep_match_get_relative_path :: proc(match: rawptr) -> cstring ---
    fff_grep_match_get_line_number :: proc(match: rawptr) -> u64 ---
    fff_grep_match_get_line_content :: proc(match: rawptr) -> cstring ---
    fff_grep_match_get_match_ranges_count :: proc(match: rawptr) -> u32 ---
    fff_grep_match_get_match_range :: proc(match: rawptr, index: u32) -> ^C_Range ---
    finder_count :: proc(folder: cstring, weights: ^Weights, limit: f64, out: ^Count) -> bool ---
    fuzzy_match :: proc(query: cstring, haystacks: [^]cstring, count: uint, out: [^]u32, capacity: uint) -> uint ---
}

// What a walk of a folder by fff's rules counts.
Count :: struct {
    files, folders, path_bytes: u64,
}

// bytes = base + per_file * files + per_folder * folders + per_path_byte * path_bytes
Weights :: struct {
    base, per_file, per_folder, per_path_byte: f64,
}

@(private)
C_Range :: struct {
    start, end: u32,
}

// The head of FffDirSearchResult; fff has no getter for its count.
@(private)
C_Folders :: struct {
    items:  [^]C_Folder,
    scores: rawptr,
    count:  u32,
}

@(private)
C_Folder :: struct {
    relative_path:       cstring,
    dir_name:            cstring,
    max_access_frecency: i32,
}

// Indexes folder and watches it; picks are remembered in frecency_path, a folder made if missing.
// problem is temp-allocated.
open :: proc(folder, frecency_path: string) -> (finder: Finder, problem: string, ok: bool) {
    options := Create_Options {
        version = CREATE_OPTIONS_VERSION,
        base_path = strings.clone_to_cstring(folder, context.temp_allocator),
        frecency_db_path = strings.clone_to_cstring(frecency_path, context.temp_allocator),
        watch = true,
        enable_home_dir_scanning = true,
    }
    handle: rawptr
    handle, problem, ok = result_take(fff_create_instance_with(&options))
    return Finder(handle), problem, ok
}

close :: proc(finder: Finder) {
    fff_destroy(finder)
}

// The index moves to folder and scans it again.
move :: proc(finder: Finder, folder: string) -> (problem: string, ok: bool) {
    _, problem, ok = result_take(fff_restart_index(finder, strings.clone_to_cstring(folder, context.temp_allocator)))
    return
}

// folder walked by fff's rules. False when the weights' guess passed limit bytes and the walk
// stopped; count is then what was counted so far.
count :: proc(folder: string, weights: Weights, limit: f64) -> (counted: Count, within: bool) {
    weights := weights
    within = finder_count(strings.clone_to_cstring(folder, context.temp_allocator), &weights, limit, &counted)
    return
}

// The indices of haystacks that match query by fff's matcher, best first, at most count of them.
// Temp-allocated.
fuzzy :: proc(query: string, haystacks: []string, count: int) -> []int {
    texts := make([]cstring, len(haystacks), context.temp_allocator)
    for haystack, index in haystacks {
        texts[index] = strings.clone_to_cstring(haystack, context.temp_allocator)
    }
    found := make([]u32, count, context.temp_allocator)
    written := fuzzy_match(strings.clone_to_cstring(query, context.temp_allocator), raw_data(texts), len(texts), raw_data(found), uint(count))
    indices := make([]int, written, context.temp_allocator)
    for &index, position in indices {
        index = int(found[position])
    }
    return indices
}

// While true, a search sees only part of the folder.
scanning :: proc(finder: Finder) -> bool {
    return fff_is_scanning(finder)
}

// The best files for query, at most count. Temp-allocated.
files_search :: proc(finder: Finder, query: string, count: int) -> []Found {
    handle, _, ok := result_take(fff_search(finder, strings.clone_to_cstring(query, context.temp_allocator), nil, 0, 0, u32(count), 0, 0))
    if !ok {
        return nil
    }
    defer fff_free_search_result(handle)
    found := make([]Found, fff_search_result_get_count(handle), context.temp_allocator)
    for &file, index in found {
        item := fff_search_result_get_item(handle, u32(index))
        file = {
            strings.clone_from_cstring(fff_file_item_get_relative_path(item), context.temp_allocator),
            strings.clone_from_cstring(fff_file_item_get_git_status(item), context.temp_allocator),
        }
    }
    return found
}

// The best folders for query, at most count. Temp-allocated.
folders_search :: proc(finder: Finder, query: string, count: int) -> []Found {
    handle, _, ok := result_take(fff_search_directories(finder, strings.clone_to_cstring(query, context.temp_allocator), nil, 0, 0, u32(count)))
    if !ok {
        return nil
    }
    folders := (^C_Folders)(handle)
    defer fff_free_dir_search_result(folders)
    found := make([]Found, folders.count, context.temp_allocator)
    for &folder, index in found {
        folder.path = strings.clone_from_cstring(folders.items[index].relative_path, context.temp_allocator)
    }
    return found
}

// Lines holding query as plain text, case-blind while it is all lowercase, from the file at
// offset on, for about budget_milliseconds. next is the offset the following call goes on from,
// while finished is false. Temp-allocated.
grep :: proc(finder: Finder, query: string, offset, budget_milliseconds: int) -> (found: []Grep_Match, next: int, finished: bool) {
    handle, _, ok := result_take(fff_live_grep_ex(finder, strings.clone_to_cstring(query, context.temp_allocator), 0, 0, 0, true, u32(offset), 0, u64(budget_milliseconds), true, 0, 0, false))
    if !ok {
        return nil, 0, true
    }
    defer fff_free_grep_result(handle)
    found = make([]Grep_Match, fff_grep_result_get_count(handle), context.temp_allocator)
    for &line, index in found {
        match := fff_grep_result_get_match(handle, u32(index))
        line = {
            path   = strings.clone_from_cstring(fff_grep_match_get_relative_path(match), context.temp_allocator),
            number = int(fff_grep_match_get_line_number(match)),
            text   = strings.clone_from_cstring(fff_grep_match_get_line_content(match), context.temp_allocator),
        }
        if fff_grep_match_get_match_ranges_count(match) > 0 {
            matched := fff_grep_match_get_match_range(match, 0)
            line.match_start, line.match_end = int(matched.start), int(matched.end)
        }
    }
    next = int(fff_grep_result_get_next_file_offset(handle))
    return found, next, next == 0  // fff gives 0 once every file was searched
}

// query led to path, so path ranks higher for it next time.
pick_record :: proc(finder: Finder, query, path: string) {
    result_take(fff_track_query(finder, strings.clone_to_cstring(query, context.temp_allocator), strings.clone_to_cstring(path, context.temp_allocator)))
}

// problem is temp-allocated.
@(private)
result_take :: proc(result: ^C_Result) -> (handle: rawptr, problem: string, ok: bool) {
    defer fff_free_result(result)
    if !result.success {
        return nil, strings.clone_from_cstring(result.error, context.temp_allocator), false
    }
    return result.handle, "", true
}
