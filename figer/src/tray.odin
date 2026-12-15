// :tray ITEM, a tray item's menu, from kippsrv's tray/<item>/menu/<id> facts: the level open, and
// a Back row in a submenu. Enter on a submenu opens it; on an entry it clicks it and closes figer.
// :tray alone lists the tray's applications, and enter opens one's menu.
package figer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"

Tray :: struct {
    title:   string,
    entries: Rows,
}

Tray_Back :: struct {}

Tray_Entry :: struct {
    id:         string,
    submenu:    bool,
    selectable: bool,  // not a separator, and enabled
}

Tray_Application :: struct {
    item: string,
}

Tray_Row :: union {
    Tray_Back,
    Tray_Entry,
    Tray_Application,
}

tray: Tray
tray_item: string           // the query's item, whose menu is shown
tray_levels: [dynamic]string // the entry ids opened, the top's "0" first
tray_told: int              // how many levels kippsrv was told opened
tray_rows: [dynamic]Tray_Row // each list row's, in its order; the tick's

@(init)
tray_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"tray", paged(tray_page, &tray, tray_start, tray_fill, tray_act), false})
}

tray_start :: proc(figer: ^Figer) {
    append(&tray_levels, strings.clone("0"))
}

tray_fill :: proc(figer: ^Figer, query: string) {
    item := strings.trim_space(query)
    if item != tray_item {
        // (hole figer-text-copies) query cloned per change; a Text.
        delete(tray_item)
        tray_item = strings.clone(item)
        tray_levels_clear()
        append(&tray_levels, strings.clone("0"))
        tray.entries.list.cursor = 0
    }
    if tray_item == "" {
        tray.title = "Applications"
        tray_applications_make()
        return
    }
    // some applications fill a level only when told it opens
    for tray_told < len(tray_levels) && tray_request("open", tray_levels[tray_told]) {
        tray_told += 1
    }
    item_topic := fmt.tprintf("tray/%s", tray_item)
    title := kipp.value(kippsrv.facts[item_topic] or_else "", "title")
    tray.title = title != "" ? title : tray_item
    tray_rows_make(item_topic)
}

tray_levels_clear :: proc() {
    for level in tray_levels {
        delete(level)
    }
    clear(&tray_levels)
    tray_told = 0
}

// Each registered item, by its title, with its icon as the bar draws it.
tray_applications_make :: proc() {
    clear(&tray.entries.items)
    clear(&tray_rows)
    topics := make([dynamic]string, context.temp_allocator)
    for topic, payload in kippsrv.facts {
        if strings.has_prefix(topic, "tray/") && kipp.value(payload, "state") == "registered" {
            append(&topics, topic)
        }
    }
    slice.sort(topics[:])
    for topic in topics {
        payload := kippsrv.facts[topic]
        item := topic[len("tray/"):]
        title := kipp.value(payload, "title")
        append(&tray_rows, Tray_Application{item})
        append(&tray.entries.items, ui.Item{icon = tray_icon(payload), label = title != "" ? title : item})
    }
}

tray_icon :: proc(payload: string) -> ui.Icon {
    pixmap, name, folder := kipp.value(payload, "pixmap"), kipp.value(payload, "icon"), kipp.value(payload, "icon_path")
    switch {
    case pixmap != "":               return ui.Icon_Path(pixmap)
    case name != "" && folder != "": return ui.Icon_Name_In{folder, name}
    case name != "":                 return ui.Icon_Name(name)
    }
    return nil
}

// The open level's entries, by position, under a Back row in a submenu.
tray_rows_make :: proc(item_topic: string) {
    clear(&tray.entries.items)
    clear(&tray_rows)
    if len(tray_levels) > 1 {
        append(&tray_rows, Tray_Back{})
        append(&tray.entries.items, ui.Item{label = "‹ Back"})
    }
    prefix := fmt.tprintf("%s/menu/", item_topic)
    parent := tray_levels[len(tray_levels) - 1]
    topics := make([dynamic]string, context.temp_allocator)
    for topic, payload in kippsrv.facts {
        if strings.has_prefix(topic, prefix) && kipp.value(payload, "parent") == parent {
            append(&topics, topic)
        }
    }
    slice.sort_by(topics[:], proc(first, second: string) -> bool { return tray_position(first) < tray_position(second) })
    for topic in topics {
        payload := kippsrv.facts[topic]
        separator := kipp.value(payload, "kind") == "separator"
        submenu := kipp.value(payload, "submenu") == "1"
        append(&tray_rows, Tray_Entry{topic[len(prefix):], submenu, !separator && kipp.value(payload, "enabled") == "1"})
        append(&tray.entries.items, ui.Item{label = separator ? "────────" : tray_label(payload, submenu)})
    }
}

tray_position :: proc(topic: string) -> int {
    position, _ := strconv.parse_int(kipp.value(kippsrv.facts[topic], "position"))
    return position
}

// "[x] Show hidden ›": the toggle, the label, and a mark for a submenu.
tray_label :: proc(payload: string, submenu: bool) -> string {
    on := kipp.value(payload, "state") == "1"
    mark := ""
    switch kipp.value(payload, "toggle") {
    case "check": mark = on ? "[x] " : "[ ] "
    case "radio": mark = on ? "(•) " : "( ) "
    }
    return fmt.tprintf("%s%s%s", mark, kipp.value(payload, "label"), submenu ? " ›" : "")
}

tray_act :: proc(figer: ^Figer, event: Event) {
    pick, picked := event.(Pick)
    if !picked {
        return
    }
    switch row in tray_rows[pick.row] {
    case Tray_Application:
        open(figer, "tray")
        figer.query_length += copy(figer.query[figer.query_length:], row.item)
    case Tray_Back:
        delete(pop(&tray_levels))
        tray_told = min(tray_told, len(tray_levels))
        tray.entries.list.cursor = 0
    case Tray_Entry:
        switch {
        case !row.selectable:
        case row.submenu:
            append(&tray_levels, strings.clone(row.id))
            tray.entries.list.cursor = 0
        case tray_request("click", row.id):
            ui.quit(figer)
        case:
            say(figer, "kippsrv is not running, so the entry was not clicked")
        }
    }
}

tray_request :: proc(action, entry: string) -> bool {
    return kippsrv_publish("tray/request", fmt.tprintf("action=%s", action), fmt.tprintf("item=%s", tray_item), fmt.tprintf("entry=%s", entry))
}
