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
            listing.open(&body, pearuser.workspace)
        case terminal.Terminal:
            terminal.go(&body, pearuser.workspace)
        }
    }
}

// Its two tabs in the tab row's line, then the shown one's body.
sidebar_draw :: proc(pearuser: ^Pearuser, rows: i32) {
    ctx := pearuser.ctx
    mu.layout_row(ctx, {8, 11}, 1)
    if .SUBMIT in ui.text_button(pearuser, "places", lit = pearuser.sidebar == .Places) {
        pearuser.sidebar = .Places
    }
    if .SUBMIT in ui.text_button(pearuser, "workspace", lit = pearuser.sidebar == .Workspace) {
        pearuser.sidebar = .Workspace
    }
    mu.layout_row(ctx, {-1}, rows)
    mu.layout_begin_column(ctx)
    sidebar_body_draw(pearuser)
    mu.layout_end_column(ctx)
}

// Places: home, bookmarks, drives. Workspace: a listing of t0's cwd.
// (hole places-sidebar :tags pearuser :sev gap) neither places nor the workspace listing is drawn.
sidebar_body_draw :: proc(pearuser: ^Pearuser) {
}
