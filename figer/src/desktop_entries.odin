// The desktop entries in the data dirs, read once: :apps lists them, :defaults and :env offer the
// ones that take a MIME type.
package figer

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"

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
    seen := make(map[string]struct{}, context.temp_allocator)
    for folder in application_folders() {
        paths, _ := filepath.glob(strings.concatenate({folder, "/*.desktop"}, context.temp_allocator), context.temp_allocator)
        for path in paths {
            id := strings.trim_suffix(filepath.base(path), ".desktop")
            if id in seen {
                continue
            }
            seen[id] = {}
            if entry, valid := desktop_entry_read(path, id); valid {
                append(&desktop_entries, entry)
            }
        }
    }
    slice.sort_by(desktop_entries[:], proc(first, second: Desktop_Entry) -> bool {
        return strings.to_lower(first.name, context.temp_allocator) < strings.to_lower(second.name, context.temp_allocator)
    })
}

// applications/ under $XDG_DATA_HOME, then under each of $XDG_DATA_DIRS.
application_folders :: proc() -> []string {
    folders := make([dynamic]string, context.temp_allocator)
    if home, ok := ui.path_expand("~/.local/share/applications"); ok {
        append(&folders, home)
    }
    for folder in ui.system_data_folders() {
        append(&folders, strings.concatenate({folder, "/applications"}, context.temp_allocator))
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
    group, type, name, exec, mime_types: string  // in data until the entry is known valid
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
            name = strings.trim_space(value)
        case "Exec":
            exec = exec_clean(strings.trim_space(value))
        case "Terminal":
            entry.terminal = strings.trim_space(value) == "true"
        case "NoDisplay":
            entry.no_display = strings.trim_space(value) == "true"
        case "Hidden":
            hidden = strings.trim_space(value) == "true"
        case "MimeType":
            mime_types = strings.trim_right(strings.trim_space(value), ";")
        }
    }
    if type != "Application" || hidden || name == "" || exec == "" {
        return
    }
    entry.id = strings.clone(id)
    entry.name = strings.clone(name)
    entry.exec = strings.clone(exec)
    entry.mime_types = strings.split(strings.clone(mime_types), ";")
    return entry, true
}

// Exec with its field codes taken out (figer opens no files) and %% as %, until the frame's end.
exec_clean :: proc(exec: string) -> string {
    cleaned := strings.builder_make(context.temp_allocator)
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
