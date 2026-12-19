// A folder's entries, ported from oter's pane.
package listing

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:unicode"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../hz"
import "../text"

Entry :: struct {
    name:         string,
    is_directory: bool,
    size:         Maybe(u64),  // a file's bytes; none for a folder, a pipe, or what cannot be looked at
}

Listing :: struct {
    archive:   Maybe(Archive_Contents),  // the last entered, kept so back and forward reach it
    directory: ui.Path,
    entries:   [dynamic]Entry,
    list:      ui.List,
    problem:   os.Error,  // from reading the folder
    read:      u64,  // entries' own number, new each time they are read, which no other listing's has
    folders:   int,  // of entries
    chosen:    int,  // of list.selected, counted after each change
    back:      [dynamic]string,  // folders left, the nearest last
    forward:   [dynamic]string,  // folders gone back from, the nearest last
    renaming:  Maybe(Renaming),
    globs:     Maybe([]string),  // a file matching none is left out; folders always show. Borrowed
}

// Names typed in at once, each its own one-line text, which every text op acts on together.
Renaming :: struct {
    texts:   [dynamic]text.Text,  // each's path the entry's
    by_name: map[string]int,  // an entry's name, in its text's path, to its text
}

SPOTS_MAX :: 256

// Every listing's so far; previews read folders off the frame.
@(private = "file")
reads: u64

// Where a listing was in a folder: the entry at its cursor, and its scroll.
@(private = "file")
Spot :: struct {
    folder, name: ui.Path,
    scroll:       int,
}

// Every listing's: a listing coming back to a folder, by any way, lands on its spot. Past
// SPOTS_MAX the oldest is overwritten. Previews read folders off the frame, hence the lock.
@(private = "file")
spots: [SPOTS_MAX]Spot
@(private = "file")
spots_oldest: int
@(private = "file")
spots_lock: sync.Mutex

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
            ui.list_cursor_put(&listing.list, index)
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
    return archive_holding(listing, ui.path_string(&listing.directory))
}

// Its spot is kept, for the next listing of its folder; before close, where a person leaves it.
leave :: proc(listing: ^Listing) {
    spot_keep(listing)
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
    archive_drop(listing)
    rename_end(listing)
}

// The selected entries, else the one at the cursor, each name typed in with its caret at the
// end, in place of any rename before. Not inside an archive, nor in an empty folder.
rename_begin :: proc(listing: ^Listing) -> (problem: string, ok: bool) {
    if _, inside := in_archive(listing); inside {
        return "an archive's entries are not renamed", false
    }
    if listing.list.cursor >= len(listing.entries) {
        return "nothing to rename here", false
    }
    rename_end(listing)
    renaming: Renaming
    names := make([dynamic]string, context.temp_allocator)
    for selected, index in listing.list.selected {
        if selected {
            append(&names, listing.entries[index].name)
        }
    }
    if len(names) == 0 {
        append(&names, listing.entries[listing.list.cursor].name)
    }
    renaming.texts = make([dynamic]text.Text, 0, len(names))  // never grown: by_name's keys point into its paths
    for name in names {
        append(&renaming.texts, text.Text{})
        typed_in := &renaming.texts[len(renaming.texts) - 1]
        text.open_name(typed_in, path_of(listing, name), name)
        renaming.by_name[filepath.base(ui.path_string(&typed_in.path))] = len(renaming.texts) - 1
    }
    listing.renaming = renaming
    return "", true
}

rename_end :: proc(listing: ^Listing) {
    renaming, is_renaming := listing.renaming.?
    if !is_renaming {
        return
    }
    for &each in renaming.texts {
        text.close(&each)
    }
    delete(renaming.texts)
    delete(renaming.by_name)
    listing.renaming = nil
}

// The renamed entries' paths, and the names typed for them, of the names changed.
// Temp-allocated.
renames :: proc(listing: ^Listing) -> (paths, names: []string, renaming: bool) {
    held := listing.renaming.? or_return
    changed_paths := make([dynamic]string, context.temp_allocator)
    changed_names := make([dynamic]string, context.temp_allocator)
    for &each in held.texts {
        name := text.contents(&each)
        path := ui.path_string(&each.path)
        if name != filepath.base(path) {
            append(&changed_paths, path)
            append(&changed_names, name)
        }
    }
    return changed_paths[:], changed_names[:], true
}

// The names typed in, while it renames.
renaming_texts :: proc(listing: ^Listing) -> (texts: []text.Text, renaming: bool) {
    held := listing.renaming.? or_return
    return held.texts[:], true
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

// Leaves out the files matching none of globs, from now on; read again when they changed.
globs_set :: proc(listing: ^Listing, globs: Maybe([]string)) {
    held, holds := listing.globs.?
    given, gives := globs.?
    if holds == gives && raw_data(held) == raw_data(given) && len(held) == len(given) {
        return
    }
    listing.globs = globs
    refresh(listing)
}

// Read again, the cursor and scroll kept while its entry is there.
refresh :: proc(listing: ^Listing) {
    entries_read(listing, ui.path_string(&listing.directory))
}

// Goes to directory from the one shown, which back returns to; the shown one is read again.
go :: proc(listing: ^Listing, directory: string) {
    history_push(listing, directory)
    entries_read(listing, directory)
}

// Goes to the folder above, the cursor on the one left.
up :: proc(listing: ^Listing) {
    shown := ui.path_string(&listing.directory)
    parent := parent_of(shown)
    if parent != shown {
        go_at(listing, parent, strings.clone(filepath.base(shown), context.temp_allocator))  // the listing's own is set over
    }
}

// go, the cursor on the entry called name.
go_at :: proc(listing: ^Listing, directory, name: string) {
    history_push(listing, directory)
    open_at(listing, directory, name)
}

// false when there is nowhere back to go.
back :: proc(listing: ^Listing) -> bool {
    return history_step(listing, &listing.back, &listing.forward)
}

forward :: proc(listing: ^Listing) -> bool {
    return history_step(listing, &listing.forward, &listing.back)
}

// Enter, or right in lines, goes into a folder; backspace, or left in lines, to the parent: in a
// grid the arrows move the cursor. A file entered is handed back, for a tab, temp-allocated. While it
// renames, typed text goes into every name, and the keys are binds.
draw :: proc(app: ^ui.App, listing: ^Listing, unsaved: []string) -> (file: string, opened: bool) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    if listing.problem != nil {
        mu.label(ctx, os.error_string(listing.problem))
        return
    }
    listing.list.selects = true
    listing.list.sizes = true
    if renaming, is_renaming := listing.renaming.?; is_renaming {
        listing.list.keys = .Never
        focus := ctx.focus_id
        if (focus == 0 || focus == mu.get_id(ctx, uintptr(&listing.list))) && .ALT not_in ctx.key_down_bits {
            for &each in renaming.texts {
                text.type_in(&each, strings.to_string(ctx.text_input))
            }
        }
        if .CHANGE in ui.list(app, &listing.list, len(listing.entries), Rows{listing, unsaved}, row) {
            chosen_count(listing)
        }
        return
    }
    listing.list.keys = .Unfocused_Too
    focused := ui.list_focused(app, &listing.list)
    result := ui.list(app, &listing.list, len(listing.entries), Rows{listing, unsaved}, row)
    if .CHANGE in result {
        chosen_count(listing)
    }
    presses := ui.navigation_presses(app)  // after a grid takes its arrows
    if _, inside := in_archive(listing); listing.list.held && !inside {
        ui.drag_paths_offer(app, selected_paths(listing))  // a left drag carries the selection
    }
    if !focused {
        return
    }
    if presses[.LEFT] > 0 || .BACKSPACE in ctx.key_pressed_bits {
        up(listing)
        return
    }
    if len(listing.entries) == 0 || (.SUBMIT not_in result && presses[.RIGHT] == 0) {
        return
    }
    entry := listing.entries[listing.list.cursor]
    if entry.is_directory {
        go(listing, path_of(listing, entry.name))
    } else if .SUBMIT in result {
        return path_of(listing, entry.name), true
    }
    return
}

// Whether files may be dropped into it: not inside an archive, nor while it renames.
takes_drops :: proc(listing: ^Listing) -> bool {
    _, inside := in_archive(listing)
    _, renaming := listing.renaming.?
    return !inside && !renaming
}

// The folder a drop at place goes into: the folder row there, else the one shown. Temp-allocated.
folder_at :: proc(listing: ^Listing, place: mu.Vec2) -> (folder: string, takes: bool) {
    if !takes_drops(listing) {
        return
    }
    if index, on_row := ui.list_row_at(&listing.list, len(listing.entries), place); on_row && listing.entries[index].is_directory {
        return path_of(listing, listing.entries[index].name), true
    }
    return ui.path_string(&listing.directory), true
}

// Its entries alone in rect, taking no keys or clicks: a preview's.
draw_still :: proc(app: ^ui.App, listing: ^Listing, unsaved: []string, rect: mu.Rect) {
    if listing.problem != nil {
        mu.draw_text(app.ctx, nil, ui.label_cut(os.error_string(listing.problem), int(rect.w)), {rect.x, rect.y}, app.ctx.style.colors[.TEXT])
        return
    }
    resize(&listing.list.selected, len(listing.entries))  // ui.list sizes it only when drawn
    listing.list.sizes = true
    ui.list_draw(app, &listing.list, len(listing.entries), Rows{listing, unsaved}, row, rect, false)
}

// The entry at the cursor; none in an empty folder or inside an archive, where it is not on disk.
// Temp-allocated.
cursor_path :: proc(listing: ^Listing) -> (path: string, found: bool) {
    if _, inside := in_archive(listing); inside || listing.list.cursor >= len(listing.entries) {  // refreshed since drawn
        return
    }
    return path_of(listing, listing.entries[listing.list.cursor].name), true
}

// What a row is drawn from.
@(private = "file")
Rows :: struct {
    listing: ^Listing,
    unsaved: []string,  // paths of texts changed in tabs and not saved
}

// An unsaved file's name in the warning tone, a * after it.
@(private = "file")
row :: proc(app: ^ui.App, rows: Rows, index: int) -> ui.Item {
    listing := rows.listing
    entry := listing.entries[index]
    if renaming, is_renaming := listing.renaming.?; is_renaming {
        if named, typed_in := renaming.by_name[entry.name]; typed_in {
            name := &renaming.texts[named]
            anchor, head := text.primary_ends(name)
            return {icon = icon(listing, entry), label = text.contents(name), edit = ui.Item_Edit{anchor, head}, size = entry.size}
        }
    }
    if _, inside := in_archive(listing); !inside && slice.contains(rows.unsaved, path_of(listing, entry.name)) {
        return {icon = icon(listing, entry), label = fmt.tprintf("%s*", entry.name), tone = .Warning, size = entry.size}
    }
    return {icon = icon(listing, entry), label = entry.name, size = entry.size}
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
    shown := fmt.tprintf("%d folders, %d files", listing.folders, len(listing.entries) - listing.folders)
    if listing.chosen > 0 {
        return fmt.tprintf("%s, %d selected", shown, listing.chosen)
    }
    return shown
}

// After each change of the selection.
@(private)
chosen_count :: proc(listing: ^Listing) {
    listing.chosen = slice.count(listing.list.selected[:], true)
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
    chosen_count(listing)
    return "", true
}

@(private = "file")
entry_find :: proc(listing: ^Listing, path: string) -> (index: int, found: bool) {
    context.allocator = context.temp_allocator
    if filepath.dir(path) != ui.path_string(&listing.directory) {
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
    return filepath.join({ui.path_string(&listing.directory), name}, context.temp_allocator) or_else ""
}

// Folders first, then by name, case ignored.
@(private)
entry_less :: proc(first, second: Entry) -> bool {
    if first.is_directory != second.is_directory {
        return first.is_directory
    }
    return name_less(first.name, second.name)
}

// Character by character, each lowered; a name that starts the other comes first.
@(private = "file")
name_less :: proc(first, second: string) -> bool {
    first_rest, second_rest := first, second
    for len(first_rest) > 0 && len(second_rest) > 0 {
        first_character, first_size := utf8.decode_rune_in_string(first_rest)
        second_character, second_size := utf8.decode_rune_in_string(second_rest)
        first_lower, second_lower := unicode.to_lower(first_character), unicode.to_lower(second_character)
        if first_lower != second_lower {
            return first_lower < second_lower
        }
        first_rest, second_rest = first_rest[first_size:], second_rest[second_size:]
    }
    return len(first_rest) == 0 && len(second_rest) > 0
}

@(private = "file")
history_push :: proc(listing: ^Listing, directory: string) {
    if directory == ui.path_string(&listing.directory) {
        return
    }
    append(&listing.back, strings.clone(ui.path_string(&listing.directory)))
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
    append(to, strings.clone(ui.path_string(&listing.directory)))
    entries_read(listing, folder)
    return true
}

// A rename ends when the folder shown changes, and the rows take no click for a moment. The spot
// left is kept, and the cursor lands on directory's.
@(private = "file")
entries_read :: proc(listing: ^Listing, directory: string) {
    spot_keep(listing)
    if directory != ui.path_string(&listing.directory) {
        rename_end(listing)
        ui.list_rest(&listing.list)
    }
    for entry in listing.entries {
        delete(entry.name)
    }
    clear(&listing.entries)
    clear(&listing.list.selected)
    chosen_count(listing)
    listing.list.cursor, listing.list.scroll = 0, 0
    ui.path_set(&listing.directory, directory)
    if contents, inside := in_archive(listing); inside {
        archive_read(listing, contents)
    } else {
        listing.problem = folder_read(&listing.entries, ui.path_string(&listing.directory))
        if globs, filtered := listing.globs.?; filtered {
            globs_keep(&listing.entries, globs)
        }
    }
    slice.sort_by(listing.entries[:], entry_less)
    listing.read = sync.atomic_add(&reads, 1) + 1
    listing.folders = 0
    for entry in listing.entries {
        listing.folders += int(entry.is_directory)
    }
    spot_land(listing)
}

// Folders, and the files whose name matches a glob; case is not looked at.
@(private = "file")
globs_keep :: proc(entries: ^[dynamic]Entry, globs: []string) {
    kept := 0
    for entry in entries {
        if entry.is_directory || name_matches(entry.name, globs) {
            entries[kept] = entry
            kept += 1
        } else {
            delete(entry.name)
        }
    }
    resize(entries, kept)
}

@(private = "file")
name_matches :: proc(name: string, globs: []string) -> bool {
    lower := strings.to_lower(name, context.temp_allocator)
    for glob in globs {
        if matched, _ := filepath.match(strings.to_lower(glob, context.temp_allocator), lower); matched {
            return true
        }
    }
    return false
}

// The shown folder's spot, and each folder above it with none the child on the way down.
@(private = "file")
spot_keep :: proc(listing: ^Listing) {
    folder := ui.path_string(&listing.directory)
    if folder == "" || listing.list.cursor >= len(listing.entries) {
        return
    }
    sync.guard(&spots_lock)
    spot_put(folder, listing.entries[listing.list.cursor].name, listing.list.scroll)
    for parent := parent_of(folder); parent != folder; parent = parent_of(folder) {
        if spot_find(parent) == nil {
            spot_put(parent, filepath.base(folder), 0)
        }
        folder = parent
    }
}

// Temp-allocated.
@(private = "file")
parent_of :: proc(folder: string) -> string {
    context.allocator = context.temp_allocator
    return filepath.dir(folder)
}

// Must hold spots_lock.
@(private = "file")
spot_put :: proc(folder, name: string, scroll: int) {
    spot := spot_find(folder)
    if spot == nil {
        spot = &spots[spots_oldest]
        spots_oldest = (spots_oldest + 1) % SPOTS_MAX
        ui.path_set(&spot.folder, folder)
    }
    ui.path_set(&spot.name, name)
    spot.scroll = scroll
}

// nil when folder has none. Must hold spots_lock.
@(private = "file")
spot_find :: proc(folder: string) -> ^Spot {
    for &spot in spots {
        if ui.path_string(&spot.folder) == folder {
            return &spot
        }
    }
    return nil
}

@(private = "file")
spot_land :: proc(listing: ^Listing) {
    sync.guard(&spots_lock)
    spot := spot_find(ui.path_string(&listing.directory))
    if spot == nil {
        return
    }
    for entry, index in listing.entries {
        if entry.name == ui.path_string(&spot.name) {
            listing.list.scroll = spot.scroll
            ui.list_cursor_put(&listing.list, index)
            return
        }
    }
}

// directory's entries, folders first, then by name. Temp-allocated.
read :: proc(directory: string) -> (entries: []Entry, problem: os.Error) {
    context.allocator = context.temp_allocator
    found := make([dynamic]Entry)
    problem = folder_read(&found, directory)
    slice.sort_by(found[:], entry_less)
    return found[:], problem
}

// directory's entries onto entries, each name cloned. Each entry's kind as the folder gives it,
// so only a symlink, or an entry of a file system that gives none, is looked at itself.
// os.read_all_directory opens and stats each one.
@(private)
folder_read :: proc(entries: ^[dynamic]Entry, directory: string) -> os.Error {
    folder, problem := linux.open(strings.clone_to_cstring(directory, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
    if problem != .NONE {
        return problem
    }
    defer linux.close(folder)
    buffer := make([]u8, 64 * 1024, context.temp_allocator)
    for {
        length, read_problem := linux.getdents(folder, buffer)
        if read_problem != .NONE {
            return read_problem
        }
        if length == 0 {
            return nil
        }
        offset := 0
        for entry in linux.dirent_iterate_buf(buffer[:length], &offset) {
            name := linux.dirent_name(entry)
            if name != "." && name != ".." {
                append(entries, entry_read(folder, name, entry.type))
            }
        }
    }
}

// A symlink is what its target is. Not os.stat, which opens it and waits forever on a pipe.
@(private = "file")
entry_read :: proc(folder: linux.Fd, name: string, type: linux.Dirent_Type) -> Entry {
    entry := Entry{name = strings.clone(name)}
    if type == .DIR {
        entry.is_directory = true
        return entry
    }
    status: linux.Stat
    if linux.fstatat(folder, cstring(raw_data(name)), &status, {}) != .NONE {  // name ends in a 0 in the buffer
        return entry
    }
    entry.is_directory = linux.S_ISDIR(status.mode)
    if linux.S_ISREG(status.mode) {
        entry.size = u64(status.size)
    }
    return entry
}

// The items right under the shown folder. A folder the archive only implies, by a deeper path,
// is listed too.
@(private = "file")
archive_read :: proc(listing: ^Listing, contents: Archive_Contents) {
    inner := strings.trim_prefix(strings.trim_prefix(ui.path_string(&listing.directory), contents.file), "/")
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
        entry := Entry{name = strings.clone(name), is_directory = item.is_directory || deeper != ""}
        if !entry.is_directory {
            entry.size = item.size
        }
        append(&listing.entries, entry)
    }
}
