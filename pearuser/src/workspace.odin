package pearuser

import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

Sidebar_Tab :: enum {
    Places,
    Workspace,
}

// t0's cwd.
// (hole workspace-follow :tags pearuser :sev gap :needs (terminal-shared listing-from-oter)) the workspace is never read; unlocked tabs do not follow, and busy terminals are not skipped.
workspace_follow :: proc(pearuser: ^Pearuser) {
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
// (hole places-sidebar :tags pearuser :sev gap :needs (workspace-follow)) neither places nor the workspace listing is drawn.
sidebar_body_draw :: proc(pearuser: ^Pearuser) {
}
