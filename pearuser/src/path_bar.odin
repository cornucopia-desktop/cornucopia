package pearuser

import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

// The shown tab's path; t0's is the workspace.
// (hole path-bar :tags pearuser :sev gap) the path is plain text: no button per folder, no raw typing at the right end, no scrolling (decision 19).
path_bar_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    path: string
    switch index in pearuser.shown {
    case T0:
        path = pearuser.workspace
    case Tab_Index:
        path, _ = tab_path(&pearuser.tabs[index])
    }
    mu.draw_text(pearuser.ctx, nil, ui.label_cut(path, int(rect.w)), {rect.x, rect.y}, pearuser.ctx.style.colors[.TEXT])
}
