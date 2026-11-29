// A folder's entries, ported from oter's pane.
package listing

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../hz"

Entry :: struct {
    name:         string,
    is_directory: bool,
}

Listing :: struct {
    archive:   Maybe(Archive_Contents),  // the last entered, kept so back and forward reach it
    directory: string,
    entries:   [dynamic]Entry,
    list:      ui.List,
    problem:   os.Error,  // from reading the folder
    back:      [dynamic]string,  // folders left, the nearest last
    forward:   [dynamic]string,  // folders gone back from, the nearest last
}

// Inside it, a listing's directory is file, then the path inside it.
Archive_Contents :: struct {
    file:  string,
    items: []hz.Item,
}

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

// Goes into the archive file as into a folder, to directory inside it: file itself for its root.
// Takes items.
archive_enter :: proc(listing: ^Listing, file: string, items: []hz.Item, directory: string) {
    contents := Archive_Contents{strings.clone(file), items}  // file may be the held archive's own
    kept := strings.clone(directory, context.temp_allocator)  // and directory the listing's own
    archive_drop(listing)
    listing.archive = contents
    go(listing, kept)
}

// Whether path, under the archive's own, is in it, and a folder: stored as one, or holding a
// deeper item. The archive's own path is its root.
archive_find :: proc(contents: Archive_Contents, path: string) -> (is_directory, found: bool) {
    inner := strings.trim_prefix(strings.trim_prefix(path, contents.file), "/")
    if inner == "" {
        return true, true
    }
    for item in contents.items {
        if item.path == inner {
            return item.is_directory, true
        }
        if strings.has_prefix(item.path, inner) && strings.has_prefix(item.path[len(inner):], "/") {
            return true, true
        }
    }
    return false, false
}

// The held archive, while the listing shows a folder inside it.
in_archive :: proc(listing: ^Listing) -> (contents: Archive_Contents, inside: bool) {
    return archive_holding(listing, listing.directory)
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
    archive_drop(listing)
}

@(private = "file")
archive_drop :: proc(listing: ^Listing) {
    if contents, held := listing.archive.?; held {
        delete(contents.file)
        hz.items_delete(contents.items)
    }
    listing.archive = nil
}

// The held archive, if directory is in it.
@(private = "file")
archive_holding :: proc(listing: ^Listing, directory: string) -> (contents: Archive_Contents, inside: bool) {
    contents = listing.archive.? or_return
    rest := strings.trim_prefix(directory, contents.file)
    return contents, len(rest) < len(directory) && (rest == "" || rest[0] == '/')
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
    result := ui.list(app, &listing.list, len(listing.entries), listing, proc(app: ^ui.App, listing: ^Listing, index: int) -> ui.Item {
        entry := listing.entries[index]
        return {icon = icon(listing, entry), label = entry.name}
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

// Inside an archive there is no file on disk to look at.
@(private = "file")
icon :: proc(listing: ^Listing, entry: Entry) -> ui.Icon {
    if _, inside := in_archive(listing); !inside {
        return ui.Icon_Path(path_of(listing, entry.name))
    }
    if entry.is_directory {
        return ui.Icon_Name("folder")
    }
    return ui.Icon_File_Name(entry.name)
}

// How many folders, files and selected. Temp-allocated.
status :: proc(listing: ^Listing) -> string {
    folders, selected := 0, 0
    for entry in listing.entries {
        folders += int(entry.is_directory)
    }
    for chosen in listing.list.selected {
        selected += int(chosen)
    }
    shown := fmt.tprintf("%d folders, %d files", folders, len(listing.entries) - folders)
    if selected > 0 {
        return fmt.tprintf("%s, %d selected", shown, selected)
    }
    return shown
}

// The entry under the cursor; none in an empty folder. Temp-allocated.
cursor_path :: proc(listing: ^Listing) -> (path: string, ok: bool) {
    if len(listing.entries) == 0 {
        return
    }
    return path_of(listing, listing.entries[listing.list.cursor].name), true
}

// Temp-allocated.
selected_paths :: proc(listing: ^Listing) -> []string {
    paths := make([dynamic]string, context.temp_allocator)
    for selected, index in listing.list.selected {
        if selected {
            append(&paths, path_of(listing, listing.entries[index].name))
        }
    }
    return paths[:]
}

// Selects these and nothing else; each must be an entry of the shown folder, or nothing changes.
select_paths :: proc(listing: ^Listing, paths: []string) -> (missing: string, ok: bool) {
    indexes := make([dynamic]int, context.temp_allocator)
    for path in paths {
        index, found := entry_find(listing, path)
        if !found {
            return path, false
        }
        append(&indexes, index)
    }
    resize(&listing.list.selected, len(listing.entries))  // ui.list sizes it only when drawn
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
    if contents, inside := in_archive(listing); inside {
        archive_read(listing, contents)
    } else {
        folder_read(listing)
    }
    slice.sort_by(listing.entries[:], entry_less)
}

@(private = "file")
folder_read :: proc(listing: ^Listing) {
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
}

// The items right under the shown folder. A folder the archive only implies, by a deeper path,
// is listed too.
@(private = "file")
archive_read :: proc(listing: ^Listing, contents: Archive_Contents) {
    inner := strings.trim_prefix(strings.trim_prefix(listing.directory, contents.file), "/")
    seen := make(map[string]bool, context.temp_allocator)
    for item in contents.items {
        rest := item.path
        if inner != "" {
            if !strings.has_prefix(rest, inner) || !strings.has_prefix(rest[len(inner):], "/") {
                continue
            }
            rest = rest[len(inner) + 1:]
        }
        name, _, deeper := strings.partition(rest, "/")
        if name == "" || name in seen {
            continue
        }
        seen[name] = true
        append(&listing.entries, Entry{strings.clone(name), item.is_directory || deeper != ""})
    }
}
