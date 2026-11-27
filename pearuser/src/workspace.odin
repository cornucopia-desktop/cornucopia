package pearuser

import "core:os"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import "listing"
import "terminal"

Sidebar_Tab :: enum {
    Places,
    Workspace,
}

// t0's cwd, once t0 has started. When it moves, each unlocked listing goes there and each unlocked
// terminal not running a job cds there.
workspace_follow :: proc(pearuser: ^Pearuser) {
    folder, ok := terminal.folder(&pearuser.t0)
    if !ok || folder == pearuser.workspace {
        return
    }
    delete(pearuser.workspace)
    pearuser.workspace = strings.clone(folder)
    listing.open(&pearuser.workspace_listing, pearuser.workspace)
    for &tab in pearuser.tabs {
        if tab.locked {
            continue
        }
        #partial switch &body in tab.body {
        case listing.Listing:
            listing.go(&body, pearuser.workspace)
        case terminal.Terminal:
            terminal.go(&body, pearuser.workspace)
        }
    }
}

// Back, forward and the title beside the path bar; the switch between its two tabs beside the
// button row; the shown one's body down the rest. A rule at its right edge.
sidebar_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    ctx := pearuser.ctx
    band(pearuser, rect, 1)
    band(pearuser, {rect.x, rect.y, rect.w, 1}, 2)
    mu.layout_set_next(ctx, {rect.x, rect.y, 2, 1}, false)
    if .SUBMIT in ui.glyph_button(pearuser, '\U000f004d') {
        history_step(pearuser, listing.back)
    }
    mu.layout_set_next(ctx, {rect.x + 3, rect.y, 2, 1}, false)
    if .SUBMIT in ui.glyph_button(pearuser, '\U000f0054') {
        history_step(pearuser, listing.forward)
    }
    mu.draw_text(ctx, nil, "pearuser", {rect.x + 7, rect.y}, ctx.style.colors[.TEXT])
    mu.layout_set_next(ctx, {rect.x, rect.y + 1, 8, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "places", lit = pearuser.sidebar == .Places) {
        pearuser.sidebar = .Places
    }
    mu.layout_set_next(ctx, {rect.x + 9, rect.y + 1, 11, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "workspace", lit = pearuser.sidebar == .Workspace) {
        pearuser.sidebar = .Workspace
    }
    rule := ui.color(ui.palette(pearuser)[3])
    for row in 0 ..< rect.h {
        mu.draw_text(ctx, nil, "│", {rect.x + rect.w - 1, rect.y + row}, rule)
    }
    column_begin(ctx, {rect.x, rect.y + 2, rect.w - 1, max(rect.h - 2, 1)})
    sidebar_body_draw(pearuser)
    mu.layout_end_column(ctx)
}

// Back or forward in the shown listing; other tabs have no history.
history_step :: proc(pearuser: ^Pearuser, step: proc(listing: ^listing.Listing) -> bool) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            step(shown)
        }
    }
}

// Places: home, then the bookmarks; one entered takes the shown listing there, else opens a tab.
// Workspace: a listing of t0's cwd; a file entered opens a tab. Each takes the keys only once
// clicked.
// (hole places-drives :tags pearuser :sev gap) places shows no drives; where they come from is open (ws.md).
sidebar_body_draw :: proc(pearuser: ^Pearuser) {
    mu.layout_row(pearuser.ctx, {-1}, -1)
    switch pearuser.sidebar {
    case .Places:
        places_draw(pearuser)
    case .Workspace:
        pearuser.workspace_listing.list.focus_only = true
        if file, opened := listing.draw(pearuser, &pearuser.workspace_listing); opened {
            tab_open(pearuser, file)
        }
    }
}

// ui.list hands its row proc only the app, so the places being drawn sit here.
@(private = "file")
places_drawn: []string

@(private = "file")
places_draw :: proc(pearuser: ^Pearuser) {
    places := make([dynamic]string, context.temp_allocator)
    append(&places, os.get_env("HOME", context.temp_allocator))
    for bookmark in pearuser.configuration.bookmarks {
        append(&places, home_expand(bookmark))
    }
    places_drawn = places[:]
    pearuser.places.focus_only = true
    result := ui.list(pearuser, &pearuser.places, len(places), proc(app: ^ui.App, index: int) -> ui.Item {
        return {icon = ui.Icon_Path(places_drawn[index]), label = home_shorten(places_drawn[index])}
    })
    if .SUBMIT not_in result {
        return
    }
    place := places[pearuser.places.cursor]
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            listing.go(shown, place)
            return
        }
    }
    tab_open(pearuser, place)
}

// ~ is home. Temp-allocated.
home_expand :: proc(path: string) -> string {
    if path == "~" || strings.has_prefix(path, "~/") {
        return strings.concatenate({os.get_env("HOME", context.temp_allocator), path[1:]}, context.temp_allocator)
    }
    return path
}

// Home as ~. Temp-allocated.
@(private = "file")
home_shorten :: proc(path: string) -> string {
    home := os.get_env("HOME", context.temp_allocator)
    if home != "" && (path == home || strings.has_prefix(path, strings.concatenate({home, "/"}, context.temp_allocator))) {
        return strings.concatenate({"~", path[len(home):]}, context.temp_allocator)
    }
    return path
}
