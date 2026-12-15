// ctrl+f over the shown tab: the popup is the host's; which tab it is over is pearuser's.
package pearuser

import "core:strings"
import ui "libs:libsc2ui/src"
import "host"
import "listing"
import "text"

// Over the tab at index, which is shown; with the tab's last query.
find_popup_open :: proc(pearuser: ^Pearuser, index: Tab_Index) -> (problem: string, ok: bool) {
    tab := &pearuser.tabs[index]
    if shown, is_listing := &tab.body.(listing.Listing); is_listing {
        return host.find_open(pearuser, shown, u64(tab.number), tab.find_query)
    }
    if shown, is_text := tab_text(tab); is_text {
        return host.find_open(pearuser, shown, u64(tab.number), tab.find_query)
    }
    return "only a text or a listing has a find", false
}

find_popup_draw :: proc(pearuser: ^Pearuser) {
    if pearuser.find == nil {
        return
    }
    target, valid := find_target(pearuser, pearuser.find)
    if !valid || host.find_draw(pearuser, target, pearuser.area_drawn) {
        find_popup_close(pearuser)
    }
}

// The query is kept as the tab's last; its matches are no longer lit.
find_popup_close :: proc(pearuser: ^Pearuser) {
    if index, open := tab_numbered(pearuser, Tab_Number(pearuser.find.owner)); open {
        tab := &pearuser.tabs[index]
        delete(tab.find_query)
        tab.find_query = strings.clone(host.find_query(pearuser))
        if shown, is_text := tab_text(tab); is_text {
            text.find_clear(shown)
        }
    }
    host.find_free(pearuser)
}

// The find's tab while it is still shown and still what the find started on.
@(private = "file")
find_target :: proc(pearuser: ^Pearuser, find: ^host.Find) -> (target: host.Find_Target, valid: bool) {
    index := tab_numbered(pearuser, Tab_Number(find.owner)) or_return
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
