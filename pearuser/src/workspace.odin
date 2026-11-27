package pearuser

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
    mu.layout_set_next(ctx, {rect.x, rect.y, 3, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "←") {
        history_step(pearuser, listing.back)
    }
    mu.layout_set_next(ctx, {rect.x + 4, rect.y, 3, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "→") {
        history_step(pearuser, listing.forward)
    }
    mu.draw_text(ctx, nil, "pearuser", {rect.x + 9, rect.y}, ctx.style.colors[.TEXT])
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
@(private = "file")
history_step :: proc(pearuser: ^Pearuser, step: proc(listing: ^listing.Listing) -> bool) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            step(shown)
        }
    }
}

// Places: home, bookmarks, drives. Workspace: a listing of t0's cwd.
// (hole places-sidebar :tags pearuser :sev gap) neither places nor the workspace listing is drawn.
sidebar_body_draw :: proc(pearuser: ^Pearuser) {
}
