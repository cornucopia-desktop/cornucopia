// ctrl+f's popup over a text or a listing (ws.md decision 38), on the right of a rect the app
// gives: the query, then all, then each match in order. The row under the cursor is what the
// target shows: on all, where the find started; on a match, that match selected. Enter keeps it,
// all selecting every match; escape on a match leaves the caret or cursor there, nothing selected.
package host

import "core:fmt"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../helix"
import "../listing"
import "../text"

FIND_COLUMNS :: 60
FIND_QUERY_BYTES :: 256

Find :: struct {
    owner:    u64,  // what the app opened it over
    place:    Find_Place,
    query:    [FIND_QUERY_BYTES]u8,
    length:   int,
    searched: ui.Fixed_Text(FIND_QUERY_BYTES),  // the query the matches are of
    list:     ui.List,
    shown:    int,  // the row the tab shows
    found:    [dynamic]int,  // a listing's entries that match searched
    read:     u64,  // the listing's read they are of
}

Find_Place :: union #no_nil {
    text.Place,
    listing.Place,
}

// What a find works on, as it is this frame.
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
    columns: int,  // an item's
}

// Over target, which owner names to the app. It opens with the text every selection holds, when
// they hold the same; else empty.
find_open :: proc(host: ^Host, target: Find_Target, owner: u64) -> (problem: string, ok: bool) {
    query := ""
    place: Find_Place
    switch shown in target {
    case ^listing.Listing:
        if _, renaming := shown.renaming.?; renaming {
            return "a listing renaming has no find", false
        }
        place = listing.place_keep(shown)
    case ^text.Text:
        if alike, same := text.selections_alike(shown); same && len(alike) <= FIND_QUERY_BYTES {
            query = alike
        }
        place = text.place_keep(shown)
    }
    find := new(Find)
    find.owner, find.place = owner, place
    find.length = copy(find.query[:], query)
    ui.fixed_set(&find.searched, query)
    host.find = find
    if shown, is_text := target.(^text.Text); is_text {
        text.find(shown, query)
    }
    return "", true
}

// Over the right of area; whether it ended this frame, for the app to call find_free.
find_draw :: proc(host: ^Host, target: Find_Target, area: mu.Rect) -> (ended: bool) {
    find := host.find
    ctx := host.ctx
    presses := ui.navigation_presses(host)
    columns := clamp(i32(FIND_COLUMNS), 4, max(area.w - 1, 4))  // its shadow's column inside the area
    rect := mu.Rect{area.x + area.w - columns - 1, area.y + 1, columns, max(area.h - 2, 4)}
    rows := int(rect.h) - 3  // the margins and the query
    ui.popup_begin_at(host, "find", rect)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&find.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, find.query[:], &find.length)
    query := string(find.query[:find.length])
    fresh := query != ui.fixed_string(&find.searched)
    found: []int
    count: int
    switch shown in target {
    case ^text.Text:
        count = fresh ? text.find(shown, query) : len(shown.found)
    case ^listing.Listing:
        if fresh || find.read != shown.read {
            clear(&find.found)
            append(&find.found, ..listing.find(shown, query))
            find.read = shown.read
        }
        found = find.found[:]
        count = len(found)
    }
    if fresh {
        ui.fixed_set(&find.searched, query)
        find.list.cursor, find.list.scroll = 0, 0
    }
    step := presses[.DOWN] - presses[.UP]
    if find.list.cursor == 0 && step > 0 && count > 0 && host.settings.find_start == .Cursor {
        find.list.cursor = 1 + find_after(find, target, found) + step - 1
    } else {
        find.list.cursor += step
    }
    find.list.cursor = clamp(find.list.cursor, 0, count)
    find.list.keys = .Never
    ui.list_follow(&find.list, rows)
    mu.layout_row(ctx, {-1}, -1)
    item_columns := int(columns) - 3  // the popup's margins and the list's scrollbar
    chosen := .SUBMIT in ui.list(host, &find.list, count + 1, Find_Rows{target, found, count, item_columns}, find_row)
    ui.popup_end(host)
    ui.input_take(host)
    if find.list.cursor != find.shown || fresh {
        find_show(find, target, found, find.list.cursor)
        find.shown = find.list.cursor
    }
    switch {
    case entered || chosen:
        if find.list.cursor == 0 && count > 0 {
            find_select_all(find, target, found)
        }
        return true
    case presses[.ESCAPE] > 0:
        if find.list.cursor > 0 {
            find_leave_at(target, found, find.list.cursor - 1)
        }
        return true
    }
    return false
}

find_free :: proc(host: ^Host) {
    find := host.find
    host.find = nil
    switch place in find.place {
    case text.Place:
        text.place_free(place)
    case listing.Place:
        listing.place_free(place)
    }
    delete(find.list.selected)
    delete(find.found)
    free(find)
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

// all and its count, then a text's match as its line number, aligned, and its line from the start,
// shifted only so the match shows, the match underlined; or a listing's entry.
@(private = "file")
find_row :: proc(app: ^ui.App, rows: Find_Rows, index: int) -> ui.Item {
    if index == 0 {
        return {label = fmt.tprintf("all (%d)", rows.count)}
    }
    switch shown in rows.target {
    case ^text.Text:
        line, start, end, number := text.found_line(shown, index - 1)
        trimmed := line_shown(line, start, end, number)
        digits := len(fmt.tprint(helix.line_count(shown.document)))
        prefix := fmt.tprintf("%*d  ", digits, number)
        room := rows.columns - int(ui.text_width(nil, prefix))
        match := trimmed.text[trimmed.match_start:trimmed.match_end]
        shown_part := ui.label_around(trimmed.text, 0, 0, room)  // the start kept, the end cut
        at := trimmed.match_start
        if int(ui.text_width(nil, trimmed.text[:trimmed.match_end])) > room {
            shown_part = ui.label_around(trimmed.text, trimmed.match_start, trimmed.match_end, room)
            at = strings.index(shown_part, match)
        }
        item := ui.Item{label = strings.concatenate({prefix, shown_part}, context.temp_allocator)}
        if at >= 0 && match != "" && strings.has_prefix(shown_part[min(at, len(shown_part)):], match) {
            item.marked = {len(prefix) + at, len(prefix) + at + len(match)}
        }
        return item
    case ^listing.Listing:
        entry := shown.entries[rows.found[index - 1]]
        icon := entry.is_directory ? ui.Icon(ui.Icon_Name("folder")) : ui.Icon(ui.Icon_File_Name(entry.name))
        return {icon = icon, label = entry.name}
    }
    return {}
}
