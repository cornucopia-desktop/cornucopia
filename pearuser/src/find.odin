// ctrl+f's popup over the shown text or listing (ws.md decision 38), on the right of the area:
// the query, then all, then each match in order. The row under the cursor is what the tab shows:
// on all, where the find started; on a match, that match selected. Enter keeps it, all selecting
// every match; escape on a match leaves the caret or cursor there, nothing selected.
package pearuser

import "core:fmt"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "listing"
import "text"

FIND_COLUMNS :: 40
FIND_QUERY_BYTES :: 256

Find :: struct {
    tab:      Tab_Number,
    place:    Find_Place,
    query:    [FIND_QUERY_BYTES]u8,
    length:   int,
    // (hole query-fixed) searched cloned per search from query; a [FIND_QUERY_BYTES]u8 and a length.
    searched: string,  // the query the matches are of
    list:     ui.List,
    shown:    int,  // the row the tab shows
}

Find_Place :: union #no_nil {
    text.Place,
    listing.Place,
}

// The tab a find works on, as it is this frame.
@(private = "file")
Find_Target :: union #no_nil {
    ^text.Text,
    ^listing.Listing,
}

// What the popup's rows are drawn from.
@(private = "file")
Find_Rows :: struct {
    target:  Find_Target,
    found:   []int,  // a listing's matching entries
    count:   int,
    columns: int,
}

// Over the tab at index, which is shown. It opens with the text every selection holds, when they
// hold the same; else with the tab's last query.
// (hole host-popups) by Tab_Number into pearuser.tabs, placed over area_drawn; a find over a ^text.Text or ^listing.Listing and a rect the app gives.
find_popup_open :: proc(pearuser: ^Pearuser, index: Tab_Index) -> (problem: string, ok: bool) {
    tab := &pearuser.tabs[index]
    query := tab.find_query
    place: Find_Place
    if shown, is_listing := &tab.body.(listing.Listing); is_listing {
        if _, renaming := shown.renaming.?; renaming {
            return "a listing renaming has no find", false
        }
        place = listing.place_keep(shown)
    } else if shown, is_text := tab_text(tab); is_text {
        if alike, same := text.selections_alike(shown); same && len(alike) <= FIND_QUERY_BYTES {
            query = alike
        }
        place = text.place_keep(shown)
    } else {
        return "only a text or a listing has a find", false
    }
    // (hole popup-inline :tags (memory pearuser) :sev polish) Find, Picker and text Completion are new'd and freed, though only one is up at a time; inline Maybe values, no new or free.
    find := new(Find)
    find.tab, find.place = tab.number, place
    find.length = copy(find.query[:], query)
    find.searched = strings.clone(query)
    pearuser.find = find
    if shown, is_text := tab_text(tab); is_text {
        text.find(shown, query)
    }
    return "", true
}

find_popup_draw :: proc(pearuser: ^Pearuser) {
    find := pearuser.find
    if find == nil {
        return
    }
    target, valid := find_target(pearuser, find)
    if !valid {
        find_popup_close(pearuser)
        return
    }
    ctx := pearuser.ctx
    presses := ui.navigation_presses(pearuser)
    area := pearuser.area_drawn
    columns := clamp(i32(FIND_COLUMNS), 3, max(area.w - 1, 3))  // its shadow's column inside the area
    rect := mu.Rect{area.x + area.w - columns - 1, area.y + 1, columns, max(area.h - 2, 4)}
    rows := int(rect.h) - 3  // the margins and the query
    ui.popup_begin_at(pearuser, "find", rect)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&find.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, find.query[:], &find.length)
    query := string(find.query[:find.length])
    fresh := query != find.searched
    found: []int
    count: int
    switch shown in target {
    case ^text.Text:
        count = fresh ? text.find(shown, query) : len(shown.found)
    case ^listing.Listing:
        found = listing.find(shown, query)  // each frame: a refresh may read its folder again
        count = len(found)
    }
    if fresh {
        delete(find.searched)
        find.searched = strings.clone(query)
        find.list.cursor, find.list.scroll = 0, 0
    }
    step := presses[.DOWN] - presses[.UP]
    if find.list.cursor == 0 && step > 0 && count > 0 && pearuser.configuration.find_start == .Cursor {
        find.list.cursor = 1 + find_after(find, target, found) + step - 1
    } else {
        find.list.cursor += step
    }
    find.list.cursor = clamp(find.list.cursor, 0, count)
    find.list.keys = .Never
    ui.list_follow(&find.list, rows)
    mu.layout_row(ctx, {-1}, -1)
    chosen := .SUBMIT in ui.list(pearuser, &find.list, count + 1, Find_Rows{target, found, count, int(columns)}, find_row)
    ui.popup_end(pearuser)
    ui.input_take(pearuser)
    if find.list.cursor != find.shown || fresh {
        find_show(find, target, found, find.list.cursor)
        find.shown = find.list.cursor
    }
    switch {
    case entered || chosen:
        if find.list.cursor == 0 && count > 0 {
            find_select_all(find, target, found)
        }
        find_popup_close(pearuser)
    case presses[.ESCAPE] > 0:
        if find.list.cursor > 0 {
            find_leave_at(target, found, find.list.cursor - 1)
        }
        find_popup_close(pearuser)
    }
}

// The query is kept as the tab's last; its matches are no longer lit.
find_popup_close :: proc(pearuser: ^Pearuser) {
    find := pearuser.find
    pearuser.find = nil
    if index, open := tab_numbered(pearuser, find.tab); open {
        tab := &pearuser.tabs[index]
        delete(tab.find_query)
        tab.find_query = strings.clone(string(find.query[:find.length]))
        if shown, is_text := tab_text(tab); is_text {
            text.find_clear(shown)
        }
    }
    switch place in find.place {
    case text.Place:
        text.place_free(place)
    case listing.Place:
        listing.place_free(place)
    }
    delete(find.searched)
    delete(find.list.selected)
    free(find)
}

// The find's tab while it is still shown and still what the find started on.
@(private = "file")
find_target :: proc(pearuser: ^Pearuser, find: ^Find) -> (target: Find_Target, valid: bool) {
    index := tab_numbered(pearuser, find.tab) or_return
    if shown, is_tab := pearuser.shown.(Tab_Index); !is_tab || shown != index {
        return
    }
    tab := &pearuser.tabs[index]
    switch &place in find.place {
    case text.Place:
        shown := tab_text(tab) or_return
        return shown, true
    case listing.Place:
        shown := (&tab.body.(listing.Listing)) or_return
        _, renaming := shown.renaming.?
        return shown, !renaming && ui.path_string(&shown.directory) == ui.path_string(&place.directory)
    }
    return
}

// row 0 shows where the find started; a match's row, the match selected.
@(private = "file")
find_show :: proc(find: ^Find, target: Find_Target, found: []int, row: int) {
    switch shown in target {
    case ^text.Text:
        if row == 0 {
            text.place_restore(shown, find.place.(text.Place))
        } else {
            text.found_select(shown, row - 1)
        }
    case ^listing.Listing:
        if row == 0 {
            listing.place_restore(shown, &find.place.(listing.Place))
        } else {
            listing.found_select(shown, found[row - 1])
        }
    }
}

// The match the first down goes to with (find :start cursor).
@(private = "file")
find_after :: proc(find: ^Find, target: Find_Target, found: []int) -> int {
    switch shown in target {
    case ^text.Text:
        return text.found_after(shown, find.place.(text.Place))
    case ^listing.Listing:
        return listing.found_after(found, find.place.(listing.Place))
    }
    return 0
}

@(private = "file")
find_select_all :: proc(find: ^Find, target: Find_Target, found: []int) {
    switch shown in target {
    case ^text.Text:
        text.found_select_all(shown, find_after(find, target, found))
    case ^listing.Listing:
        listing.found_select_all(shown, found)
    }
}

// The caret or cursor at the match, nothing selected.
@(private = "file")
find_leave_at :: proc(target: Find_Target, found: []int, match: int) {
    switch shown in target {
    case ^text.Text:
        text.found_caret(shown, match)
    case ^listing.Listing:
        listing.found_cursor(shown, found[match])
    }
}

// all and its count, then a text's match as its line number and as much of its line as fits
// around it, or a listing's entry.
@(private = "file")
find_row :: proc(app: ^ui.App, rows: Find_Rows, index: int) -> ui.Item {
    if index == 0 {
        return {label = fmt.tprintf("all (%d)", rows.count)}
    }
    switch shown in rows.target {
    case ^text.Text:
        line, start, end, number := text.found_line(shown, index - 1)
        trimmed := line_shown(line, start, end, number)
        prefix := fmt.tprintf("%d: ", number)
        room := rows.columns - 1 - int(ui.text_width(nil, prefix))  // the scrollbar
        return {label = strings.concatenate({prefix, ui.label_around(trimmed.text, trimmed.match_start, trimmed.match_end, room)}, context.temp_allocator)}
    case ^listing.Listing:
        entry := shown.entries[rows.found[index - 1]]
        icon := entry.is_directory ? ui.Icon(ui.Icon_Name("folder")) : ui.Icon(ui.Icon_File_Name(entry.name))
        return {icon = icon, label = entry.name}
    }
    return {}
}
