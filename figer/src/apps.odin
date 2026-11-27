// :apps, the default home: the apps, and the home names while the query starts with ':'.
package figer

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "../../libsc2ui/src"

Apps :: struct {
    apps: Rows,
}

// An app's desktop entry; id is its file name without .desktop.
Desktop_Entry :: struct {
    id, name, exec: string,
    terminal:       bool,
    no_display:     bool,      // a handler only, for :defaults, not for the list
    mime_types:     []string,
}

// What a row of the list starts.
Apps_Target :: union {
    Desktop_Entry,
    Home,
}

apps: Apps
apps_targets: [dynamic]Apps_Target
desktop_entries: [dynamic]Desktop_Entry
desktop_entries_read_done: bool
apps_read: bool
apps_query: string

@(init)
apps_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"apps", paged(apps_page, &apps, apps_fill, apps_act)})
}

apps_fill :: proc(figer: ^Figer, query: string) {
    if !apps_read {
        desktop_entries_read()
        apps_read = true
        apps_filter(query)
    }
    if query != apps_query {
        apps_filter(query)
    }
}

// The rows for the query: home names after a ':', else the apps whose name has it, those it
// starts first.
apps_filter :: proc(query: string) {
    delete(apps_query)
    apps_query = strings.clone(query)
    clear(&apps.apps.items)
    clear(&apps_targets)
    apps.apps.list.cursor = 0
    if strings.has_prefix(query, ":") {
        for home in homes {
            if strings.has_prefix(home.name, query[1:]) {
                append(&apps.apps.items, ui.Item{ui.Icon_Name("system-run"), home.name})
                append(&apps_targets, home)
            }
        }
        return
    }
    wanted := strings.to_lower(query, context.temp_allocator)
    for starts in ([?]bool{true, false}) {
        for entry in desktop_entries {
            name := strings.to_lower(entry.name, context.temp_allocator)
            if !entry.no_display && strings.has_prefix(name, wanted) == starts && strings.contains(name, wanted) {
                append(&apps.apps.items, ui.Item{ui.Icon_App(entry.id), entry.name})
                append(&apps_targets, entry)
            }
        }
    }
}

apps_act :: proc(figer: ^Figer, event: Event) {
    pick, picked := event.(Pick)
    if !picked {
        return
    }
    switch target in apps_targets[pick.row] {
    case Desktop_Entry:
        if target.terminal {
            run(figer, target.exec)
            return
        }
        ui.shell_detach(target.exec)
        ui.quit(figer)
    case Home:
        open(figer, target.name)
    }
}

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
