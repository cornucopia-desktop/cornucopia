// One picker for every fuzzy pick: a popup with a query field over the best matches from fff's
// index of the folder it picks from (decision 37), its files' lines that grep finds, or given
// rows. Enter picks the row under the cursor, and the line that asked goes on with it; escape
// ends that line.
package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import mu "../../vendor/microui"
import lua "vendor:lua/5.4"
import "fff"

// What fff's index is picked for.
// (hole lsp-files-changed :tags editor :sev gap) no popup lists the files an edit changes, each with its diff, to accept.
Pick_Kind :: enum {
    File,
    Folder,
    Grep,
}

PICKER_COLUMNS :: 80
PICKER_ROWS :: 16
PICKER_FOUND :: PICKER_ROWS * 4  // at most
GREP_BUDGET :: 20  // milliseconds of grep a frame

// What a picker picks from: fff's index, its files or its folders, or given rows.
Picker_Source :: union #no_nil {
    Pick_Kind,
    Given_Rows,
}

Given_Rows :: distinct []Given_Row

// label is matched and shown; value is what the pick gives.
Given_Row :: struct {
    label, value: string,
}

// Its arena holds the given rows.
Picker :: struct {
    source:      Picker_Source,
    query:       [256]u8,
    length:      int,
    searched:    Maybe(string),  // the query found holds matches for
    left:        Search_Left,
    found:       [dynamic]Picker_Row,  // their text in found_arena
    found_arena: virtual.Arena,
    list:        ui.List,
    arena:       virtual.Arena,
    line:        ^lua.State,  // waits for the pick
}

// What the last search left for the next frame, the query unchanged.
Search_Left :: union #no_nil {
    Search_Done,
    Search_Again,  // fff was still scanning: search from the start
    Grep_From,  // the file grep goes on from
}

Search_Done :: struct {}
Search_Again :: struct {}
Grep_From :: distinct int

// value is as its source gave it: a path under the indexed folder, or a given row's.
Picker_Row :: struct {
    value: string,
    shown: Picker_Shown,
}

// A grep row is laid out as it is drawn, to the popup's width.
Picker_Shown :: union #no_nil {
    ui.Item,
    Grep_Shown,
}

// The line's text, the bytes of it the query matched, and its number from 1.
Grep_Shown :: struct {
    text:                   string,
    match_start, match_end: int,
    number:                 int,
}

// fff's index moves to folder first. No popup is up.
picker_open :: proc(pearuser: ^Pearuser, kind: Pick_Kind, folder: string, line: ^lua.State) {
    picker := new(Picker)
    picker.line = line
    picker.source = kind
    if !finder_within_warning(pearuser, folder) {
        pearuser.question = Index_Question{strings.clone(folder), picker}
        return
    }
    picker_show(pearuser, picker, folder)
}

// One of rows, those with an empty label left out. No popup is up.
picker_open_rows :: proc(pearuser: ^Pearuser, rows: []Given_Row, line: ^lua.State) {
    picker := new(Picker)
    picker.line = line
    allocator := virtual.arena_allocator(&picker.arena)
    given := make([dynamic]Given_Row, allocator)
    for each in rows {
        if each.label != "" {
            append(&given, Given_Row{strings.clone(each.label, allocator), strings.clone(each.value, allocator)})
        }
    }
    picker.source = Given_Rows(given[:])
    pearuser.picker = picker
}

// Once folder is indexed; else the line ends.
picker_show :: proc(pearuser: ^Pearuser, picker: ^Picker, folder: string) {
    if _, placed := finder_place(pearuser, folder); !placed {
        line_drop(pearuser, picker.line)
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
    _, settled := picker.left.(Search_Done)
    if searched, done := picker.searched.?; !done || searched != query || !settled {
        picker_search(pearuser, picker, query)
    }
    presses := ui.navigation_presses(pearuser)
    rows := clamp(i32(pearuser.screen.rows) - 6, 1, PICKER_ROWS)
    picker.list.cursor = clamp(picker.list.cursor + presses[.DOWN] - presses[.UP], 0, max(len(picker.found) - 1, 0))
    ui.list_follow(&picker.list, int(rows))
    ui.popup_begin(pearuser, "picker", picker_columns(pearuser), rows + 1)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&picker.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, picker.query[:], &picker.length)
    mu.layout_row(ctx, {-1}, rows)
    chosen := .SUBMIT in ui.list(pearuser, &picker.list, len(picker.found), picker, picker_row)
    ui.popup_end(pearuser)
    ui.input_take(pearuser)
    switch {
    case (entered || chosen) && len(picker.found) > 0:
        picker_pick(pearuser, picker, picker.found[picker.list.cursor], strings.clone(query, context.temp_allocator))
    case presses[.ESCAPE] > 0:
        picker_close(pearuser)
    }
}

// The picker goes, then the line that asked goes on with row: an indexed path made whole, with its
// line for grep, or a given row's value. query must outlive the picker.
@(private = "file")
picker_pick :: proc(pearuser: ^Pearuser, picker: ^Picker, row: Picker_Row, query: string) {
    line := picker.line
    value := strings.clone(row.value, context.temp_allocator)
    source := picker.source
    pearuser.picker = nil
    picker_free(picker)
    switch kind in source {
    case Pick_Kind:
        finder := pearuser.finder.?
        path := filepath.join({finder.folder, strings.trim_suffix(value, "/")}, context.temp_allocator) or_else ""
        switch kind {
        case .File, .Folder:
            fff.pick_record(finder.index, query, value)
            line_give(pearuser, line, path)
        case .Grep:
            line_give(pearuser, line, path, row.shown.(Grep_Shown).number)
        }
    case Given_Rows:
        line_give(pearuser, line, value)
    }
}

// The line that asked ends.
picker_close :: proc(pearuser: ^Pearuser) {
    if picker := pearuser.picker; picker != nil {
        pearuser.picker = nil
        line_drop(pearuser, picker.line)
        picker_free(picker)
    }
}

// A new query, or one fff was still scanning for, searches from the start; else grep goes on from
// the file it stopped at. Either wakes the next frame while more may come. Given rows keep their
// order for an empty query.
@(private = "file")
picker_search :: proc(pearuser: ^Pearuser, picker: ^Picker, query: string) {
    searched, done := picker.searched.?
    fresh := !done || searched != query
    offset := 0
    if from, grepping := picker.left.(Grep_From); grepping && !fresh {
        offset = int(from)
    } else {
        clear(&picker.found)
        virtual.arena_free_all(&picker.found_arena)
    }
    picker.left = Search_Done{}
    switch source in picker.source {
    case Pick_Kind:
        finder := pearuser.finder.?.index
        scanning := fff.scanning(finder)
        switch source {
        case .File:
            for each in fff.files_search(finder, query, PICKER_FOUND) {
                label := each.path
                if each.git_status != "clean" && each.git_status != "" {
                    label = fmt.tprintf("%s  %s", each.path, each.git_status)
                }
                picker_row_add(picker, each.path, ui.Item{ui.Icon_File_Name(filepath.base(each.path)), label})
            }
        case .Folder:
            for each in fff.folders_search(finder, query, PICKER_FOUND) {
                picker_row_add(picker, each.path, ui.Item{ui.Icon_Name("folder"), each.path})
            }
        case .Grep:
            if query != "" {
                picker_grep(picker, finder, query, offset)
            }
        }
        if scanning {
            picker.left = Search_Again{}
        }
    case Given_Rows:
        picker_given(picker, source, query)
    }
    if fresh {
        picker.list.cursor, picker.list.scroll = 0, 0
    }
    if done {
        delete(searched)
    }
    picker.searched = strings.clone(query)
    picker.list.cursor = min(picker.list.cursor, max(len(picker.found) - 1, 0))
    if _, settled := picker.left.(Search_Done); !settled {
        ui.wake()
    }
}

// One budget of grep matches from offset, each trimmed with its match kept on the same characters.
// What the budget leaves is the picker's next search.
@(private = "file")
picker_grep :: proc(picker: ^Picker, finder: fff.Finder, query: string, offset: int) {
    found, next, finished := fff.grep(finder, query, offset, GREP_BUDGET)
    for each in found[:min(len(found), PICKER_FOUND - len(picker.found))] {
        text := strings.trim_left_space(each.text)
        cut := len(each.text) - len(text)
        text = strings.trim_right_space(text)
        start := clamp(each.match_start - cut, 0, len(text))
        shown := Grep_Shown{text, start, clamp(each.match_end - cut, start, len(text)), each.number}
        picker_row_add(picker, each.path, shown)
    }
    if !finished && len(picker.found) < PICKER_FOUND {
        picker.left = Grep_From(next)
    }
}

// The first rows when the query is empty, else the best fuzzy matches of their labels.
@(private = "file")
picker_given :: proc(picker: ^Picker, rows: Given_Rows, query: string) {
    if query == "" {
        for each in rows[:min(len(rows), PICKER_FOUND)] {
            picker_row_add(picker, each.value, ui.Item{nil, each.label})
        }
        return
    }
    labels := make([]string, len(rows), context.temp_allocator)
    for each, index in rows {
        labels[index] = each.label
    }
    for index in fff.fuzzy(query, labels, PICKER_FOUND) {
        picker_row_add(picker, rows[index].value, ui.Item{nil, rows[index].label})
    }
}

// value and shown's texts are copied into found_arena; an icon's name is a file's base name or a
// fixed one.
@(private = "file")
picker_row_add :: proc(picker: ^Picker, value: string, shown: Picker_Shown) {
    allocator := virtual.arena_allocator(&picker.found_arena)
    shown := shown
    switch &each in shown {
    case ui.Item:
        each.label = strings.clone(each.label, allocator)
        if name, is_file := each.icon.(ui.Icon_File_Name); is_file {
            each.icon = ui.Icon_File_Name(strings.clone(string(name), allocator))
        }
    case Grep_Shown:
        each.text = strings.clone(each.text, allocator)
    }
    append(&picker.found, Picker_Row{strings.clone(value, allocator), shown})
}

// The popup's width in cells, for its widgets.
@(private = "file")
picker_columns :: proc(app: ^ui.App) -> i32 {
    return clamp(i32(app.screen.columns) - 6, 1, PICKER_COLUMNS)
}

// A grep row keeps its path:line whole, then as much of the line as fits around the match.
@(private = "file")
picker_row :: proc(app: ^ui.App, picker: ^Picker, index: int) -> ui.Item {
    row := picker.found[index]
    switch shown in row.shown {
    case ui.Item:
        return shown
    case Grep_Shown:
        prefix := fmt.tprintf("%s:%d: ", row.value, shown.number)
        room := int(picker_columns(app)) - 1 - ui.ICON_COLUMNS - 1 - int(ui.text_width(nil, prefix))  // the scrollbar, the icon and its space
        label := strings.concatenate({prefix, ui.label_around(shown.text, shown.match_start, shown.match_end, room)}, context.temp_allocator)
        return {ui.Icon_File_Name(filepath.base(row.value)), label}
    }
    return {}
}

picker_free :: proc(picker: ^Picker) {
    delete(picker.found)
    virtual.arena_destroy(&picker.found_arena)
    if searched, done := picker.searched.?; done {
        delete(searched)
    }
    delete(picker.list.selected)
    virtual.arena_destroy(&picker.arena)
    free(picker)
}
