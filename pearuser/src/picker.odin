// One picker for every fuzzy pick: a popup with a query field over the best matches from fff's
// index of the folder it picks from (decision 37), its files' lines that grep finds, or the lines
// a |pick| block was given. Enter picks the row under the cursor, and the line that asked goes on
// with it.
package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import mu "../../vendor/microui"
import "fff"

// One a Pick source names.
Pick_Kind :: enum {
    File,
    Folder,
    Grep,
}

PICK_SOURCES := [Pick_Kind]string {
    .File   = "pick",
    .Folder = "pick-folder",
    .Grep   = "grep",
}

PICKER_COLUMNS :: 80
PICKER_ROWS :: 16
PICKER_FOUND :: PICKER_ROWS * 4  // at most
GREP_BUDGET :: 20  // milliseconds of grep a frame

// What a picker picks from: fff's index, its files or its folders, or given lines.
Picker_Source :: union #no_nil {
    Pick_Kind,
    Given_Lines,
}

Given_Lines :: distinct []string

// Its arena holds the line, which goes on from step next, and the given lines.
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
    line:        Line,
    next:        int,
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

// value is as its source gave it: a path under the indexed folder, with grep's :line after it,
// or a given line.
Picker_Row :: struct {
    value: string,
    shown: Picker_Shown,
}

// A grep row is laid out as it is drawn, to the popup's width.
Picker_Shown :: union #no_nil {
    ui.Item,
    Grep_Shown,
}

// The line's text, and the bytes of it the query matched.
Grep_Shown :: struct {
    text:                   string,
    match_start, match_end: int,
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
// (hole lua-api-waiting :tags lines :needs (lua-api line-coroutine) :sev gap) pick, the file operations and programs go on with a line's next step, not by resuming a yielded coroutine.
picker_open :: proc(pearuser: ^Pearuser, pick: Pick, line: Line, next: int) {
    if popup_refused(pearuser) {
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
    if popup_refused(pearuser) {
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
        picked := picker.found[picker.list.cursor].value
        if kind, indexed := picker.source.(Pick_Kind); indexed {
            finder := pearuser.finder.?
            switch kind {
            case .File, .Folder:
                fff.pick_record(finder.index, query, picked)
                picked = filepath.join({finder.folder, strings.trim_suffix(picked, "/")}, context.temp_allocator) or_else ""
            case .Grep:
                picked = path_within(filepath.join({finder.folder, picked}, context.temp_allocator) or_else "", pearuser.workspace)
            }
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

// A new query, or one fff was still scanning for, searches from the start; else grep goes on from
// the file it stopped at. Either wakes the next frame while more may come. Given lines keep their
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
            if query == "" {
                break
            }
            found, next, finished := fff.grep(finder, query, offset, GREP_BUDGET)
            for each in found[:min(len(found), PICKER_FOUND - len(picker.found))] {
                text := strings.trim_left_space(each.text)
                cut := len(each.text) - len(text)
                text = strings.trim_right_space(text)
                start := clamp(each.match_start - cut, 0, len(text))
                shown := Grep_Shown{text, start, clamp(each.match_end - cut, start, len(text))}
                picker_row_add(picker, fmt.tprintf("%s:%d", each.path, each.number), shown)
            }
            if !finished && len(picker.found) < PICKER_FOUND {
                picker.left = Grep_From(next)
            }
        }
        if scanning {
            picker.left = Search_Again{}
        }
    case Given_Lines:
        if query == "" {
            for each in source[:min(len(source), PICKER_FOUND)] {
                picker_row_add(picker, each, ui.Item{nil, each})
            }
        } else {
            for index in fff.fuzzy(query, ([]string)(source), PICKER_FOUND) {
                picker_row_add(picker, source[index], ui.Item{nil, source[index]})
            }
        }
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
        path := row.value[:strings.last_index_byte(row.value, ':')]
        prefix := fmt.tprintf("%s: ", row.value)
        room := int(picker_columns(app)) - 1 - ui.ICON_COLUMNS - 1 - int(ui.text_width(nil, prefix))  // the scrollbar, the icon and its space
        label := strings.concatenate({prefix, ui.label_around(shown.text, shown.match_start, shown.match_end, room)}, context.temp_allocator)
        return {ui.Icon_File_Name(filepath.base(path)), label}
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
