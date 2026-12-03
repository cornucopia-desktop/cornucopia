package pearuser

import mu "../../vendor/microui"
import "listing"
import "preview"

// The area, and the preview's share of it cut from its right.
preview_split :: proc(pearuser: ^Pearuser, area: mu.Rect) -> (rest, panel: mu.Rect) {
    columns := area.w * i32(pearuser.configuration.preview_percent) / 100
    rest = {area.x, area.y, area.w - columns, area.h}
    panel = {area.x + rest.w, area.y, columns, area.h}
    return
}

preview_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    preview.take(&pearuser.preview)
    if path, found := preview_subject(pearuser); found {
        size := max(rect.w * i32(pearuser.screen.cell_width), rect.h * i32(pearuser.screen.cell_height))
        preview.follow(&pearuser.preview, path, size)
    } else {
        preview.unfollow(&pearuser.preview)
    }
    preview.draw(pearuser, &pearuser.preview, unsaved_paths(pearuser), rect)
}

// The cursor's entry in the listing that has the keys: the shown tab's, or the sidebar's
// workspace. Temp-allocated.
// (hole preview-archive :tags pearuser :sev gap) an entry inside an archive shows nothing: it is not on disk until extracted.
@(private = "file")
preview_subject :: proc(pearuser: ^Pearuser) -> (path: string, found: bool) {
    switch pearuser.pane {
    case .Area:
        shown, _, is_listing := shown_listing(pearuser)
        if is_listing {
            return listing.cursor_path(shown)
        }
    case .Sidebar:
        if pearuser.sidebar == .Workspace {
            return listing.tree_cursor_path(&pearuser.workspace_tree)
        }
    }
    return
}
