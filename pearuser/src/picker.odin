// One picker for every fuzzy pick: a popup with a query field over the best matches from fff's
// index of the folder it picks from (decision 37). Enter picks the row under the cursor, and the
// line that asked goes on with its path.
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

// Its arena holds the line, which goes on from step next.
Picker :: struct {
    kind:     Pick_Kind,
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
    if pearuser.picker != nil || pearuser.question != nil {
        say(pearuser, "answer the popup first")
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
    picker := new(Picker)
    picker.kind, picker.next = pick.kind, next
    picker.line = line_clone(line, virtual.arena_allocator(&picker.arena))
    if !finder_within_warning(pearuser, folder) {
        pearuser.question = Index_Question{strings.clone(folder), picker}
        return
    }
    picker_show(pearuser, picker, folder)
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
        finder := pearuser.finder.?
        fff.pick_record(finder.index, query, picked)
        path := filepath.join({finder.folder, strings.trim_suffix(picked, "/")}, context.temp_allocator) or_else ""
        line, next := picker.line, picker.next
        pearuser.picker = nil
        line_continue(pearuser, line, next, path)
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

// While fff scans, the search runs again each frame, and wakes the next.
@(private = "file")
picker_search :: proc(pearuser: ^Pearuser, picker: ^Picker, query: string) {
    finder := pearuser.finder.?.index
    scanning := fff.scanning(finder)
    found: []fff.Found
    switch picker.kind {
    case .File:
        found = fff.files_search(finder, query, PICKER_ROWS * 4)
    case .Folder:
        found = fff.folders_search(finder, query, PICKER_ROWS * 4)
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

// Its path, and its git status unless clean.
@(private = "file")
picker_row :: proc(app: ^ui.App, picker: ^Picker, index: int) -> ui.Item {
    found := picker.found[index]
    icon: ui.Icon = picker.kind == .Folder ? ui.Icon_Name("folder") : ui.Icon_File_Name(filepath.base(found.path))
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
