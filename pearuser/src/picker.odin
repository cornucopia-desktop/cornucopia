// One picker for every fuzzy pick: a popup with a query field over the best matches from fff's
// index of the folder it picks from (decision 37), or from the lines a |pick| block was given.
// Enter picks the row under the cursor, and the line that asked goes on with it.
package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import "fff"

// One a Pick source names.
Pick_Kind :: enum {
    File,
    Folder,
}

PICK_SOURCES := [Pick_Kind]string {
    .File   = "pick",
    .Folder = "pick-folder",
}

PICKER_COLUMNS :: 80
PICKER_ROWS :: 16

// What a picker picks from: fff's index, its files or its folders, or given lines.
Picker_Source :: union #no_nil {
    Pick_Kind,
    Given_Lines,
}

Given_Lines :: distinct []string

// Its arena holds the line, which goes on from step next, and the given lines.
Picker :: struct {
    source:   Picker_Source,
    query:    [256]u8,
    length:   int,
    searched: Maybe(string),  // the query found holds matches for
    partial:  bool,  // found came while fff still scanned
    found:    [dynamic]fff.Found,
    list:     ui.List,
    arena:    virtual.Arena,
    line:     Line,
    next:     int,
}

pick_kind_find :: proc(name: string) -> (kind: Pick_Kind, found: bool) {
    for source, each in PICK_SOURCES {
        if source == name {
            return each, true
        }
    }
    return
}

// line waits at step next for the pick. fff's index moves to the folder picked from first.
picker_open :: proc(pearuser: ^Pearuser, pick: Pick, line: Line, next: int) {
    if picker_refused(pearuser) {
        return
    }
    folder := pearuser.workspace
    if pick.root == .Shown_Folder {
        shown_folder, problem, ok := folder_read(pearuser)
        if !ok {
            say(pearuser, problem)
            return
        }
        folder = shown_folder
    }
    picker := picker_new(line, next)
    picker.source = pick.kind
    if !finder_within_warning(pearuser, folder) {
        pearuser.question = Index_Question{strings.clone(folder), picker}
        return
    }
    picker_show(pearuser, picker, folder)
}

// A |pick| block: picks one of value's lines, and line goes on from step next with it.
picker_open_lines :: proc(pearuser: ^Pearuser, value: string, line: Line, next: int) {
    if picker_refused(pearuser) {
        return
    }
    picker := picker_new(line, next)
    given := make([dynamic]string, virtual.arena_allocator(&picker.arena))
    for each in strings.split_lines(value, context.temp_allocator) {
        if each != "" {
            append(&given, strings.clone(each, virtual.arena_allocator(&picker.arena)))
        }
    }
    picker.source = Given_Lines(given[:])
    pearuser.picker = picker
}

@(private = "file")
picker_refused :: proc(pearuser: ^Pearuser) -> bool {
    if pearuser.picker != nil || pearuser.question != nil {
        say(pearuser, "answer the popup first")
        return true
    }
    return false
}

@(private = "file")
picker_new :: proc(line: Line, next: int) -> ^Picker {
    picker := new(Picker)
    picker.next = next
    picker.line = line_clone(line, virtual.arena_allocator(&picker.arena))
    return picker
}

// Once folder is indexed; else the pick is dropped.
picker_show :: proc(pearuser: ^Pearuser, picker: ^Picker, folder: string) {
    if _, placed := finder_place(pearuser, folder); !placed {
        picker_free(picker)
        return
    }
    pearuser.picker = picker
}

// The popup, while a pick is asked; nothing under it gets this frame's keys.
picker_draw :: proc(pearuser: ^Pearuser) {
    picker := pearuser.picker
    if picker == nil {
        return
    }
    ctx := pearuser.ctx
    query := string(picker.query[:picker.length])
    if searched, done := picker.searched.?; !done || searched != query || picker.partial {
        picker_search(pearuser, picker, query)
    }
    presses := ui.navigation_presses(pearuser)
    rows := clamp(i32(pearuser.screen.rows) - 6, 1, PICKER_ROWS)
    picker.list.cursor = clamp(picker.list.cursor + presses[.DOWN] - presses[.UP], 0, max(len(picker.found) - 1, 0))
    ui.list_follow(&picker.list, int(rows))
    ui.popup_begin(pearuser, "picker", clamp(i32(pearuser.screen.columns) - 6, 1, PICKER_COLUMNS), rows + 1)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&picker.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, picker.query[:], &picker.length)
    mu.layout_row(ctx, {-1}, rows)
    chosen := .SUBMIT in ui.list(pearuser, &picker.list, len(picker.found), picker, picker_row)
    ui.popup_end(pearuser)
    ui.input_take(pearuser)
    switch {
    case (entered || chosen) && len(picker.found) > 0:
        picked := picker.found[picker.list.cursor].path
        if _, indexed := picker.source.(Pick_Kind); indexed {
            finder := pearuser.finder.?
            fff.pick_record(finder.index, query, picked)
            picked = filepath.join({finder.folder, strings.trim_suffix(picked, "/")}, context.temp_allocator) or_else ""
        }
        line, next := picker.line, picker.next
        pearuser.picker = nil
        line_continue(pearuser, line, next, picked)
        picker_free(picker)
    case presses[.ESCAPE] > 0:
        picker_close(pearuser)
    }
}

// The line that asked is dropped.
picker_close :: proc(pearuser: ^Pearuser) {
    if picker := pearuser.picker; picker != nil {
        pearuser.picker = nil
        picker_free(picker)
    }
}

// While fff scans, the search runs again each frame, and wakes the next. Given lines keep their
// order for an empty query.
@(private = "file")
picker_search :: proc(pearuser: ^Pearuser, picker: ^Picker, query: string) {
    scanning: bool
    found: []fff.Found
    switch source in picker.source {
    case Pick_Kind:
        finder := pearuser.finder.?.index
        scanning = fff.scanning(finder)
        found = source == .File ? fff.files_search(finder, query, PICKER_ROWS * 4) : fff.folders_search(finder, query, PICKER_ROWS * 4)
    case Given_Lines:
        found = make([]fff.Found, min(len(source), PICKER_ROWS * 4), context.temp_allocator)
        if query != "" {
            matches := fff.fuzzy(query, ([]string)(source), PICKER_ROWS * 4)
            found = found[:len(matches)]
            for index, rank in matches {
                found[rank].path = source[index]
            }
        } else {
            for &each, index in found {
                each.path = source[index]
            }
        }
    }
    picker_found_clear(picker)
    for each in found {
        append(&picker.found, fff.Found{strings.clone(each.path), strings.clone(each.git_status)})
    }
    if searched, done := picker.searched.?; !done || searched != query {
        picker.list.cursor, picker.list.scroll = 0, 0
    }
    if searched, done := picker.searched.?; done {
        delete(searched)
    }
    picker.searched = strings.clone(query)
    picker.list.cursor = min(picker.list.cursor, max(len(picker.found) - 1, 0))
    picker.partial = scanning
    if scanning {
        ui.wake()
    }
}

// Its path, and its git status unless clean; a given line as it is.
@(private = "file")
picker_row :: proc(app: ^ui.App, picker: ^Picker, index: int) -> ui.Item {
    found := picker.found[index]
    kind, indexed := picker.source.(Pick_Kind)
    if !indexed {
        return {nil, found.path}
    }
    icon: ui.Icon = kind == .Folder ? ui.Icon_Name("folder") : ui.Icon_File_Name(filepath.base(found.path))
    if found.git_status == "clean" || found.git_status == "" {
        return {icon, found.path}
    }
    return {icon, fmt.tprintf("%s  %s", found.path, found.git_status)}
}

@(private = "file")
picker_found_clear :: proc(picker: ^Picker) {
    for each in picker.found {
        delete(each.path)
        delete(each.git_status)
    }
    clear(&picker.found)
}

picker_free :: proc(picker: ^Picker) {
    picker_found_clear(picker)
    delete(picker.found)
    if searched, done := picker.searched.?; done {
        delete(searched)
    }
    delete(picker.list.selected)
    virtual.arena_destroy(&picker.arena)
    free(picker)
}
