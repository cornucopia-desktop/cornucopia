// A folder's entries, ported from oter's pane.
package listing

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "../../../libsc2ui/src"
import mu "../../../vendor/microui"

Entry :: struct {
    name:         string,
    is_directory: bool,
}

Listing :: struct {
    directory: string,
    entries:   [dynamic]Entry,
    list:      ui.List,
    problem:   os.Error,  // from reading the folder
    back:      [dynamic]string,  // folders left, the nearest last
    forward:   [dynamic]string,  // folders gone back from, the nearest last
}

// ui.list hands its row proc only the app, so the listing being drawn sits here.
@(private = "file")
drawn: ^Listing

// Lists directory, the cursor on its first entry.
open :: proc(listing: ^Listing, directory: string) {
    entries_read(listing, directory)
}

// Lists directory, the cursor on the entry called name.
open_at :: proc(listing: ^Listing, directory, name: string) {
    entries_read(listing, directory)
    for entry, index in listing.entries {
        if entry.name == name {
            listing.list.cursor, listing.list.scroll = index, index * 8
            break
        }
    }
}

close :: proc(listing: ^Listing) {
    for entry in listing.entries {
        delete(entry.name)
    }
    for folder in listing.back {
        delete(folder)
    }
    for folder in listing.forward {
        delete(folder)
    }
    delete(listing.entries)
    delete(listing.back)
    delete(listing.forward)
    delete(listing.list.selected)
    delete(listing.directory)
}

// Read again, the cursor kept on its entry while it is there.
refresh :: proc(listing: ^Listing) {
    if len(listing.entries) == 0 {
        open(listing, listing.directory)
        return
    }
    open_at(listing, listing.directory, strings.clone(listing.entries[listing.list.cursor].name, context.temp_allocator))
}

// Goes to directory from the one shown, which back returns to.
go :: proc(listing: ^Listing, directory: string) {
    history_push(listing)
    entries_read(listing, directory)
}

// go, the cursor on the entry called name.
go_at :: proc(listing: ^Listing, directory, name: string) {
    history_push(listing)
    open_at(listing, directory, name)
}

// false when there is nowhere back to go.
back :: proc(listing: ^Listing) -> bool {
    return history_step(listing, &listing.back, &listing.forward)
}

forward :: proc(listing: ^Listing) -> bool {
    return history_step(listing, &listing.forward, &listing.back)
}

// Enter or right goes into a folder, left or backspace to the parent. A file entered is handed
// back, for a tab.
draw :: proc(app: ^ui.App, listing: ^Listing) -> (file: string, opened: bool) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    if listing.problem != nil {
        mu.label(ctx, os.error_string(listing.problem))
        return
    }
    focused := ui.list_focused(app, &listing.list)
    presses := ui.navigation_presses(app)
    drawn = listing
    result := ui.list(app, &listing.list, len(listing.entries), proc(app: ^ui.App, index: int) -> ui.Item {
        entry := drawn.entries[index]
        return {icon = ui.Icon_Path(path_of(drawn, entry.name)), label = entry.name}
    })
    if !focused || len(listing.entries) == 0 {
        return
    }
    entry := listing.entries[listing.list.cursor]
    switch {
    case .SUBMIT in result || presses[.RIGHT] > 0:
        if entry.is_directory {
            go(listing, path_of(listing, entry.name))
        } else if .SUBMIT in result {
            return strings.clone(path_of(listing, entry.name)), true
        }
    case presses[.LEFT] > 0 || .BACKSPACE in ctx.key_pressed_bits:
        parent := filepath.dir(listing.directory)
        if parent != listing.directory {
            came_from := strings.clone(filepath.base(listing.directory), context.temp_allocator)  // the listing's own is freed
            go_at(listing, parent, came_from)
        }
    }
    return
}

// The entry under the cursor; none in an empty folder. Temp-allocated.
cursor_path :: proc(listing: ^Listing) -> (path: string, ok: bool) {
    if len(listing.entries) == 0 {
        return
    }
    return path_of(listing, listing.entries[listing.list.cursor].name), true
}

// One path a line. Temp-allocated.
selected_paths :: proc(listing: ^Listing) -> string {
    paths := make([dynamic]string, context.temp_allocator)
    for selected, index in listing.list.selected {
        if selected {
            append(&paths, path_of(listing, listing.entries[index].name))
        }
    }
    return strings.join(paths[:], "\n", context.temp_allocator)
}

// Selects these, one path a line, and nothing else; each must be an entry of the shown folder,
// or nothing changes.
select_paths :: proc(listing: ^Listing, paths: string) -> (missing: string, ok: bool) {
    indexes := make([dynamic]int, context.temp_allocator)
    for path in strings.split_lines(strings.trim_space(paths), context.temp_allocator) {
        index, found := entry_find(listing, path)
        if !found {
            return path, false
        }
        append(&indexes, index)
    }
    slice.fill(listing.list.selected[:], false)
    for index in indexes {
        listing.list.selected[index] = true
    }
    return "", true
}

@(private = "file")
entry_find :: proc(listing: ^Listing, path: string) -> (index: int, found: bool) {
    context.allocator = context.temp_allocator
    if filepath.dir(path) != listing.directory {
        return
    }
    name := filepath.base(path)
    for entry, candidate in listing.entries {
        if entry.name == name {
            return candidate, true
        }
    }
    return
}

// Temp-allocated.
path_of :: proc(listing: ^Listing, name: string) -> string {
    return filepath.join({listing.directory, name}, context.temp_allocator) or_else ""
}

// Folders first, then by name, case ignored.
@(private = "file")
entry_less :: proc(first, second: Entry) -> bool {
    if first.is_directory != second.is_directory {
        return first.is_directory
    }
    return strings.to_lower(first.name, context.temp_allocator) < strings.to_lower(second.name, context.temp_allocator)
}

@(private = "file")
history_push :: proc(listing: ^Listing) {
    append(&listing.back, strings.clone(listing.directory))
    for folder in listing.forward {
        delete(folder)
    }
    clear(&listing.forward)
}

// The nearest of from becomes the shown folder; the shown one goes onto to.
@(private = "file")
history_step :: proc(listing: ^Listing, from, to: ^[dynamic]string) -> bool {
    if len(from) == 0 {
        return false
    }
    folder := pop(from)
    defer delete(folder)
    append(to, strings.clone(listing.directory))
    entries_read(listing, folder)
    return true
}

@(private = "file")
entries_read :: proc(listing: ^Listing, directory: string) {
    for entry in listing.entries {
        delete(entry.name)
    }
    clear(&listing.entries)
    clear(&listing.list.selected)
    listing.list.cursor, listing.list.scroll = 0, 0
    kept := strings.clone(directory)  // directory may be listing.directory itself
    delete(listing.directory)
    listing.directory = kept
    infos, problem := os.read_all_directory_by_path(listing.directory, context.temp_allocator)
    listing.problem = problem
    for info in infos {
        is_directory := info.type == .Directory
        if info.type == .Symlink {
            target, stat_problem := os.stat(info.fullpath, context.temp_allocator)
            is_directory = stat_problem == nil && target.type == .Directory
        }
        append(&listing.entries, Entry{strings.clone(info.name), is_directory})
    }
    slice.sort_by(listing.entries[:], entry_less)
}
