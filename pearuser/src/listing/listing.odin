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

// Enter or right goes into a folder, left or backspace to the parent. A file entered is handed
// back, for a tab.
draw :: proc(app: ^ui.App, listing: ^Listing) -> (file: string, opened: bool) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    if listing.problem != nil {
        mu.label(ctx, os.error_string(listing.problem))
        return
    }
    list_id := mu.get_id(ctx, uintptr(&listing.list))
    focused := ctx.focus_id == list_id || ctx.focus_id == 0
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
            open(listing, path_of(listing, entry.name))
        } else if .SUBMIT in result {
            return strings.clone(path_of(listing, entry.name)), true
        }
    case presses[.LEFT] > 0 || .BACKSPACE in ctx.key_pressed_bits:
        parent := filepath.dir(listing.directory)
        if parent != listing.directory {
            came_from := strings.clone(filepath.base(listing.directory), context.temp_allocator)  // the listing's own is freed
            open_at(listing, parent, came_from)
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
