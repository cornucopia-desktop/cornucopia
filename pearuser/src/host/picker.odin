// One picker for every fuzzy pick: a popup with a query field over the best matches from fff's
// index of the folder it picks from (decision 37), its files' lines that grep finds, given rows,
// or the lines an edit changes. Enter picks the row under the cursor, and the line that asked goes
// on with it; ctrl+enter accepts the whole edit, which a footer says. Escape ends that line.
package host

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import lua "vendor:lua/5.4"
import "../fff"
import "../helix"

// What fff's index is picked for.
Pick_Kind :: enum {
    File,
    Folder,
    Grep,
}

PICKER_COLUMNS :: 80
PICKER_ROWS :: 16
PICKER_FOUND :: PICKER_ROWS * 4  // at most
GREP_BUDGET :: 20  // milliseconds of grep a frame
SCAN_SEARCH_AFTER :: 100 * time.Millisecond  // between searches while fff scans, which each slow

// What a picker picks from: fff's index, its files or its folders, given rows, or an edit to
// accept.
Picker_Source :: union #no_nil {
    Pick_Kind,
    Given_Rows,
    Edit_Review,
}

Edit_Review :: distinct helix.Edit

Given_Rows :: distinct []Given_Row

// label is matched and shown; value is what the pick gives.
Given_Row :: struct {
    label, value: string,
}

PICKER_QUERY_BYTES :: 256

// Its arena holds the given rows, or the edit.
Picker :: struct {
    source:      Picker_Source,
    query:       [PICKER_QUERY_BYTES]u8,
    length:      int,
    searched:    Maybe(ui.Fixed_Text(PICKER_QUERY_BYTES)),  // the query found holds matches for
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
    Search_Again,  // fff was still scanning: search from the start, once host.scan_timer is due
    Grep_From,  // the file grep goes on from
}

Search_Done :: struct {}
Search_Again :: struct {}
Grep_From :: distinct int

// value is as its source gave it: a path under the indexed folder, a given row's, or an edited
// file's as shown.
Picker_Row :: struct {
    value: string,
    shown: Picker_Shown,
}

// Line and given rows are laid out as they are drawn, to the popup's width.
Picker_Shown :: union #no_nil {
    ui.Item,
    Line_Shown,
    Given_Shown,
}

// A given row's label: its start is kept, as it leads with what matters most.
Given_Shown :: distinct string

// A file's line, trimmed: its text, the bytes of it matched or changed, and its number from 1.
Line_Shown :: struct {
    text:                   string,
    match_start, match_end: int,
    number:                 int,
}

// (hole picker-size-walk :tags (perf pearuser pome) :sev polish) picker_open walks the folder tree synchronously on the UI thread to check the warning limit; needs async counting or a config cap.
// fff's index moves to folder first. No popup is up.
picker_open :: proc(host: ^Host, kind: Pick_Kind, folder: string, line: ^lua.State) {
    picker := new(Picker)
    picker.line = line
    picker.source = kind
    if !finder_within_warning(host, folder) {
        host.index_asked = Index_Question{ui.path_of(folder), picker}
        return
    }
    picker_show(host, picker, folder)
}

// One of rows, those with an empty label left out. No popup is up.
picker_open_rows :: proc(host: ^Host, rows: []Given_Row, line: ^lua.State) {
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
    host.picker = picker
}

// The lines edit changes, to accept; edit is copied. No popup is up.
picker_open_edit :: proc(host: ^Host, edit: helix.Edit, line: ^lua.State) {
    picker := new(Picker)
    picker.line = line
    allocator := virtual.arena_allocator(&picker.arena)
    files := make([]helix.Edit_File, len(edit), allocator)
    for file, index in edit {
        lines := make([]helix.Edit_Line, len(file.lines), allocator)
        for each, line_index in file.lines {
            lines[line_index] = {each.number, strings.clone(each.text, allocator), each.start, each.end}
        }
        files[index] = {strings.clone(file.path, allocator), strings.clone(file.before, allocator), strings.clone(file.after, allocator), lines}
    }
    picker.source = Edit_Review(files)
    host.picker = picker
}

// Once folder is indexed; else the line ends.
picker_show :: proc(host: ^Host, picker: ^Picker, folder: string) {
    if _, placed := finder_place(host, folder); !placed {
        line_drop(host, picker.line)
        picker_free(picker)
        return
    }
    if host.scan_timer.events == nil && !ui.timer_open(&host.scan_timer) {
        say(host, "no timer for fff's scan, so what it finds shows as you type")
    }
    host.picker = picker
}

// The popup, while a pick is asked; nothing under it gets this frame's keys.
picker_draw :: proc(host: ^Host) {
    picker := host.picker
    if picker == nil {
        return
    }
    ctx := host.ctx
    query := string(picker.query[:picker.length])
    due: bool
    switch _ in picker.left {
    case Search_Done:
    case Search_Again:
        due = ui.timer_take(&host.scan_timer)
    case Grep_From:
        due = true
    }
    if searched, done := picker.searched.?; !done || ui.fixed_string(&searched) != query || due {
        picker_search(host, picker, query)
    }
    presses := ui.navigation_presses(host)
    edit, reviewing := picker.source.(Edit_Review)
    footer: i32 = reviewing ? 2 : 0
    rows := clamp(i32(host.screen.rows) - 6 - footer, 1, PICKER_ROWS)
    picker.list.keys = .Never
    picker.list.cursor = clamp(picker.list.cursor + presses[.DOWN] - presses[.UP], 0, max(len(picker.found) - 1, 0))
    ui.list_follow(&picker.list, int(rows))
    ui.popup_begin(host, "picker", picker_columns(host), rows + 1 + footer)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&picker.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, picker.query[:], &picker.length)
    mu.layout_row(ctx, {-1}, rows)
    chosen := .SUBMIT in ui.list(host, &picker.list, len(picker.found), picker, picker_row)
    if reviewing {
        mu.layout_row(ctx, {-1}, 1)
        mu.label(ctx, edit_count(helix.Edit(edit)))
        mu.label(ctx, "ctrl+enter applies · escape discards")
    }
    ui.popup_end(host)
    ui.input_take(host)
    switch {
    case reviewing && (entered || chosen) && .CTRL in ctx.key_down_bits:
        picker_accept(host, picker)
    case !reviewing && (entered || chosen) && len(picker.found) > 0:
        picker_pick(host, picker, picker.found[picker.list.cursor], query)
    case presses[.ESCAPE] > 0:
        picker_close(host)
    }
}

// The picker goes, then the line that asked goes on with row: an indexed path made whole, with its
// line for grep, or a given row's value. An edit is never picked, only accepted. The picker is
// freed once the line waits again, so row and query stay whole.
@(private = "file")
picker_pick :: proc(host: ^Host, picker: ^Picker, row: Picker_Row, query: string) {
    line := picker.line
    host.picker = nil
    defer picker_free(picker)
    #partial switch source in picker.source {
    case Pick_Kind:
        finder := &host.finder.?
        path := filepath.join({ui.path_string(&finder.folder), strings.trim_suffix(row.value, "/")}, context.temp_allocator) or_else ""
        switch source {
        case .File, .Folder:
            fff.pick_record(finder.index, query, row.value)
            line_give(host, line, path)
        case .Grep:
            line_give(host, line, path, row.shown.(Line_Shown).number)
        }
    case Given_Rows:
        line_give(host, line, row.value)
    }
}

// The picker goes, its edit is accepted, and the line that asked goes on with what that said, or
// fails with it.
@(private = "file")
picker_accept :: proc(host: ^Host, picker: ^Picker) {
    line := picker.line
    host.picker = nil
    defer picker_free(picker)
    if said, accepted := edit_accept(host, helix.Edit(picker.source.(Edit_Review))); accepted {
        line_give(host, line, said)
    } else {
        line_fail(host, line, said)
    }
}

// The line that asked ends.
picker_close :: proc(host: ^Host) {
    if picker := host.picker; picker != nil {
        host.picker = nil
        line_drop(host, picker.line)
        picker_free(picker)
    }
}

// A new query, or one fff was still scanning for, searches from the start; else grep goes on from
// the file it stopped at. Grep wakes the next frame while more may come, a scan a later one. Given
// rows keep their order for an empty query.
@(private = "file")
picker_search :: proc(host: ^Host, picker: ^Picker, query: string) {
    searched, done := picker.searched.?
    fresh := !done || ui.fixed_string(&searched) != query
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
        finder := host.finder.?.index
        scanning := fff.scanning(finder)
        switch source {
        case .File:
            for each in fff.files_search(finder, query, PICKER_FOUND) {
                label := each.path
                if each.git_status != "clean" && each.git_status != "" {
                    label = fmt.tprintf("%s  %s", each.path, each.git_status)
                }
                picker_row_add(picker, each.path, ui.Item{icon = ui.Icon_File_Name(filepath.base(each.path)), label = label})
            }
        case .Folder:
            for each in fff.folders_search(finder, query, PICKER_FOUND) {
                picker_row_add(picker, each.path, ui.Item{icon = ui.Icon_Name("folder"), label = each.path})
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
    case Edit_Review:
        picker_edit_lines(host, picker, source, query)
    }
    if fresh {
        picker.list.cursor, picker.list.scroll = 0, 0
    }
    picker.searched = ui.fixed_of(query, PICKER_QUERY_BYTES)
    picker.list.cursor = min(picker.list.cursor, max(len(picker.found) - 1, 0))
    switch _ in picker.left {
    case Search_Done:
    case Search_Again:
        ui.timer_set(&host.scan_timer, SCAN_SEARCH_AFTER)
    case Grep_From:
        ui.wake()
    }
}

// One budget of grep matches from offset, each trimmed with its match kept on the same characters.
// What the budget leaves is the picker's next search.
@(private = "file")
picker_grep :: proc(picker: ^Picker, finder: fff.Finder, query: string, offset: int) {
    found, next, finished := fff.grep(finder, query, offset, GREP_BUDGET)
    for each in found[:min(len(found), PICKER_FOUND - len(picker.found))] {
        picker_row_add(picker, each.path, line_shown(each.text, each.match_start, each.match_end, each.number))
    }
    if !finished && len(picker.found) < PICKER_FOUND {
        picker.left = Grep_From(next)
    }
}

// text trimmed of its spaces, the span from..to kept on the same characters.
line_shown :: proc(text: string, from, to, number: int) -> Line_Shown {
    trimmed := strings.trim_left_space(text)
    cut := len(text) - len(trimmed)
    trimmed = strings.trim_right_space(trimmed)
    start := clamp(from - cut, 0, len(trimmed))
    return {trimmed, start, clamp(to - cut, start, len(trimmed)), number}
}

// The first rows when the query is empty, else the best fuzzy matches of their labels.
@(private = "file")
picker_given :: proc(picker: ^Picker, rows: Given_Rows, query: string) {
    labels := make([]string, len(rows), context.temp_allocator)
    for each, index in rows {
        labels[index] = each.label
    }
    for index in matched(query, labels, PICKER_FOUND) {
        picker_row_add(picker, rows[index].value, Given_Shown(rows[index].label))
    }
}

// Every line the edit changes when the query is empty, else the best fuzzy matches of each as
// path:LINE: text.
@(private = "file")
picker_edit_lines :: proc(host: ^Host, picker: ^Picker, edit: Edit_Review, query: string) {
    rows := make([dynamic]Picker_Row, context.temp_allocator)
    labels := make([dynamic]string, context.temp_allocator)
    for file in edit {
        shown := workspace_relative(host, file.path)
        for each in file.lines {
            append(&rows, Picker_Row{shown, line_shown(each.text, each.start, each.end, each.number + 1)})
            append(&labels, fmt.tprintf("%s:%d: %s", shown, each.number + 1, each.text))
        }
    }
    for index in matched(query, labels[:], len(labels)) {
        picker_row_add(picker, rows[index].value, rows[index].shown)
    }
}

// The indexes of the first count labels when query is empty, else of the best count fuzzy matches.
@(private = "file")
matched :: proc(query: string, labels: []string, count: int) -> []int {
    if query != "" {
        return fff.fuzzy(query, labels, count)
    }
    first := make([]int, min(len(labels), count), context.temp_allocator)
    for &each, index in first {
        each = index
    }
    return first
}

// path relative to the workspace when inside it. Temp-allocated.
@(private = "file")
workspace_relative :: proc(host: ^Host, path: string) -> string {
    relative, problem := filepath.rel(host.hooks.workspace(host), path, context.temp_allocator)
    if problem != nil || strings.has_prefix(relative, "..") {
        return path
    }
    return relative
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
    case Line_Shown:
        each.text = strings.clone(each.text, allocator)
    case Given_Shown:
        each = Given_Shown(strings.clone(string(each), allocator))
    }
    append(&picker.found, Picker_Row{strings.clone(value, allocator), shown})
}

// The popup's width in cells, for its widgets.
@(private = "file")
picker_columns :: proc(app: ^ui.App) -> i32 {
    return clamp(i32(app.screen.columns) - 6, 1, PICKER_COLUMNS)
}

// A line row keeps its path:line whole, then as much of the line as fits around its span. A given
// row is cut at its end.
@(private = "file")
picker_row :: proc(app: ^ui.App, picker: ^Picker, index: int) -> ui.Item {
    row := picker.found[index]
    switch shown in row.shown {
    case ui.Item:
        return shown
    case Line_Shown:
        prefix := fmt.tprintf("%s:%d: ", row.value, shown.number)
        room := int(picker_columns(app)) - 1 - ui.ICON_COLUMNS - 1 - int(ui.text_width(nil, prefix))  // the scrollbar, the icon and its space
        label := strings.concatenate({prefix, ui.label_around(shown.text, shown.match_start, shown.match_end, room)}, context.temp_allocator)
        return {icon = ui.Icon_File_Name(filepath.base(row.value)), label = label}
    case Given_Shown:
        room := int(picker_columns(app)) - 1  // the scrollbar
        return {label = ui.label_around(string(shown), 0, 0, room)}
    }
    return {}
}

picker_free :: proc(picker: ^Picker) {
    delete(picker.found)
    virtual.arena_destroy(&picker.found_arena)
    delete(picker.list.selected)
    virtual.arena_destroy(&picker.arena)
    free(picker)
}
