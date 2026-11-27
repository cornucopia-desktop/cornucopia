// The desktop entries in the data dirs, read once: :apps lists them, :defaults and :env offer the
// ones that take a MIME type.
package figer

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// An app's desktop entry; id is its file name without .desktop.
Desktop_Entry :: struct {
    id, name, exec: string,
    terminal:       bool,
    no_display:     bool,      // a handler only, for :defaults, not for the list
    mime_types:     []string,
}

desktop_entries: [dynamic]Desktop_Entry
desktop_entries_read_done: bool

// Every Application entry in the data dirs, once, sorted by name; an earlier dir's id wins.
desktop_entries_read :: proc() {
    if desktop_entries_read_done {
        return
    }
    desktop_entries_read_done = true
    seen: map[string]bool
    defer delete(seen)
    for folder in data_folders() {
        paths, _ := filepath.glob(strings.concatenate({folder, "/applications/*.desktop"}, context.temp_allocator), context.temp_allocator)
        for path in paths {
            id := strings.trim_suffix(filepath.base(path), ".desktop")
            if id in seen {
                continue
            }
            seen[strings.clone(id)] = true
            if entry, valid := desktop_entry_read(path, id); valid {
                append(&desktop_entries, entry)
            }
        }
    }
    slice.sort_by(desktop_entries[:], proc(first, second: Desktop_Entry) -> bool {
        return strings.to_lower(first.name, context.temp_allocator) < strings.to_lower(second.name, context.temp_allocator)
    })
}

// $XDG_DATA_HOME, then each of $XDG_DATA_DIRS, with the spec's defaults.
data_folders :: proc() -> []string {
    folders := make([dynamic]string, context.temp_allocator)
    home := os.get_env("XDG_DATA_HOME", context.temp_allocator)
    if home == "" {
        home = strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.local/share"}, context.temp_allocator)
    }
    append(&folders, home)
    shared := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
    if shared == "" {
        shared = "/usr/local/share:/usr/share"
    }
    for folder in strings.split(shared, ":", context.temp_allocator) {
        append(&folders, folder)
    }
    return folders[:]
}

// The [Desktop Entry] group's key=value lines. valid is false for an entry that is not an
// Application, is Hidden (the spec's deleted), or has no Name or Exec.
desktop_entry_read :: proc(path, id: string) -> (entry: Desktop_Entry, valid: bool) {
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil {
        return
    }
    group, type := "", ""
    hidden := false
    text := string(data)
    for untrimmed in strings.split_lines_iterator(&text) {
        line := strings.trim_space(untrimmed)
        if strings.has_prefix(line, "[") {
            group = line
            continue
        }
        if group != "[Desktop Entry]" {
            continue
        }
        key, _, value := strings.partition(line, "=")
        switch strings.trim_space(key) {
        case "Type":
            type = strings.trim_space(value)
        case "Name":
            entry.name = strings.clone(strings.trim_space(value))
        case "Exec":
            entry.exec = exec_clean(strings.trim_space(value))
        case "Terminal":
            entry.terminal = strings.trim_space(value) == "true"
        case "NoDisplay":
            entry.no_display = strings.trim_space(value) == "true"
        case "Hidden":
            hidden = strings.trim_space(value) == "true"
        case "MimeType":
            entry.mime_types = strings.split(strings.clone(strings.trim_right(strings.trim_space(value), ";")), ";")
        }
    }
    entry.id = strings.clone(id)
    return entry, type == "Application" && !hidden && entry.name != "" && entry.exec != ""
}

// Exec with its field codes taken out (figer opens no files) and %% as %.
exec_clean :: proc(exec: string) -> string {
    cleaned := strings.builder_make()
    for index := 0; index < len(exec); index += 1 {
        if exec[index] != '%' || index + 1 >= len(exec) {
            strings.write_byte(&cleaned, exec[index])
            continue
        }
        index += 1
        if exec[index] == '%' {
            strings.write_byte(&cleaned, '%')
        }
    }
    return strings.trim_space(strings.to_string(cleaned))
}

desktop_entry_lists_any :: proc(entry: Desktop_Entry, types: []string) -> bool {
    for type in types {
        if slice.contains(entry.mime_types, type) {
            return true
        }
    }
    return false
}
