package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "helix"
import "listing"
import "terminal"

Sidebar_Tab :: enum {
    Places,
    Workspace,
}

// The workspace terminal's cwd, once it has started. When it moves, each unlocked listing goes
// there and each unlocked terminal not running a job cds there.
workspace_follow :: proc(pearuser: ^Pearuser) {
    folder, ok := terminal.folder(&pearuser.workspace_terminal)
    if !ok || folder == pearuser.workspace {
        return
    }
    // (hole path-fixed :tags (memory pearuser) :sev polish) long-lived paths are cloned strings freed by hand; Path :: struct {bytes: [PATH_CAPACITY :: 4096]u8, length: int} in ui, set by copy.
    delete(pearuser.workspace)
    pearuser.workspace = strings.clone(folder)
    helix.language_servers_workspace(pearuser.language_servers, pearuser.workspace)
    listing.tree_open(&pearuser.workspace_tree, pearuser.workspace)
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

// Every listing read again, the sidebar's too: a step may have changed what they show.
listings_refresh :: proc(pearuser: ^Pearuser) {
    for &tab in pearuser.tabs {
        #partial switch &body in tab.body {
        case listing.Listing:
            listing.refresh(&body)
        }
    }
    listing.tree_refresh(&pearuser.workspace_tree)
}

VERSION :: #config(VERSION, 0)  // VERSION's two digits, from build.sh
#assert(VERSION > 0, "build with -define:VERSION=NN, as build.sh does")

// Back, forward, grid, sidebar, tab mode and the version, beside the path bar. A rule at its
// right edge.
corner_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    ctx := pearuser.ctx
    band(pearuser, rect, 2)
    shown, _, is_listing := shown_listing(pearuser)
    Corner_Button :: struct {
        glyph: rune,
        line:  string,
        lit:   bool,
    }
    corner_buttons := [?]Corner_Button {
        {'\U000f004d', "back", false},
        {'\U000f0054', "forward", false},
        {'\U000f0570', "toggle_grid", is_listing && shown.list.shape == .Grid},
        {'\U000f06fd', "toggle_sidebar", pearuser.sidebar_shown},
    }
    for button, index in corner_buttons {
        mu.layout_set_next(ctx, {rect.x + 3 * i32(index), rect.y, 2, 1}, false)
        mu.push_id(ctx, uintptr(index))
        if .SUBMIT in ui.glyph_button(pearuser, button.glyph, lit = button.lit) {
            line_start(pearuser, button.line)
        }
        mu.pop_id(ctx)
    }
    title_left := rect.x + 3 * len(corner_buttons)
    title_room := rect.x + rect.w - 1 - title_left
    title := fmt.tprintf("p%02d", VERSION)
    mu.draw_text(ctx, nil, title, {title_left + (title_room - ui.text_width(nil, title)) / 2, rect.y}, ctx.style.colors[.TEXT])
    mu.draw_text(ctx, nil, "│", {rect.x + rect.w - 1, rect.y}, ui.color(ui.palette(pearuser)[3]))
}

// The switch between its two tabs beside the button row, half the width each; the shown one's
// body down the rest. A rule at its right edge.
sidebar_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    ctx := pearuser.ctx
    band(pearuser, rect, 1)
    // each tab its label and a cell each side; whatever is left goes between them
    places_width := ui.text_width(nil, "places") + 2
    workspace_width := ui.text_width(nil, "workspace") + 2
    mu.layout_set_next(ctx, {rect.x, rect.y, places_width, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "places", lit = pearuser.sidebar == .Places, centered = true) {
        pearuser.sidebar = .Places
    }
    mu.layout_set_next(ctx, {rect.x + rect.w - 1 - workspace_width, rect.y, workspace_width, 1}, false)
    if .SUBMIT in ui.text_button(pearuser, "workspace", lit = pearuser.sidebar == .Workspace, centered = true) {
        pearuser.sidebar = .Workspace
    }
    rule := ui.color(ui.palette(pearuser)[3])
    for row in 0 ..< rect.h {
        mu.draw_text(ctx, nil, "│", {rect.x + rect.w - 1, rect.y + row}, rule)
    }
    column_begin(ctx, {rect.x, rect.y + 1, rect.w - 1, max(rect.h - 1, 1)})
    sidebar_body_draw(pearuser)
    mu.layout_end_column(ctx)
}

// The area takes the keys.
area_focus :: proc(pearuser: ^Pearuser) {
    mu.set_focus(pearuser.ctx, 0)
    pearuser.pane = .Area
}

// Places: home, the bookmarks, then the drives under a separator; one entered takes the shown
// listing there, else opens a tab, and a drive is mounted or unlocked first. A bookmark pressed
// and let go over another bookmark moves there. A click on a drive
// says what it is; a double right click ejects it. Workspace: the workspace terminal's cwd as a
// tree; a folder entered opens in place, and nothing cds; a file entered opens a tab. The shown one takes the keys while the sidebar is the pane that has them;
// a click on it makes it so. Nothing in it is selected: it is pure navigation. Right, or escape,
// gives the keys to the area.
sidebar_body_draw :: proc(pearuser: ^Pearuser) {
    ctx := pearuser.ctx
    mu.layout_row(ctx, {-1}, -1)
    shown := pearuser.sidebar == .Places ? &pearuser.places : &pearuser.workspace_tree.list
    id := mu.get_id(ctx, uintptr(shown))
    if pearuser.pane == .Sidebar && ctx.focus_id == 0 {
        mu.set_focus(ctx, id)
    }
    if ctx.focus_id == id && ui.navigation_presses(pearuser)[.RIGHT] > 0 {
        sidebar_leave(pearuser)
    }
    defer if ctx.focus_id == id {
        pearuser.pane = .Sidebar
    }
    switch pearuser.sidebar {
    case .Places:
        places_draw(pearuser)
    case .Workspace:
        pearuser.workspace_tree.list.keys = .Focused
        if file, opened := listing.tree_draw(pearuser, &pearuser.workspace_tree, unsaved_paths(pearuser)); opened {
            tab_open(pearuser, file)
        }
    }
    if ctx.focus_id == id && ui.navigation_presses(pearuser)[.ESCAPE] > 0 {
        sidebar_leave(pearuser)
    }
}

@(private = "file")
sidebar_leave :: proc(pearuser: ^Pearuser) {
    ui.input_take(pearuser)  // the area's own list would move on them too
    area_focus(pearuser)
}

// The bookmark row under the mouse, where the list was last drawn. Row 0 is home.
@(private = "file")
bookmark_row_under_mouse :: proc(pearuser: ^Pearuser, count: int) -> (row: int, on_bookmark: bool) {
    row, on_bookmark = ui.list_row_at(&pearuser.places, count, pearuser.ctx.mouse_pos)
    return row, on_bookmark && row >= 1 && row <= len(pearuser.configuration.bookmarks)
}

// While a bookmark is held over another, the rows in the order it would land in.
@(private = "file")
places_preview :: proc(pearuser: ^Pearuser, rows: []Place_Row) {
    moving, is_moving := pearuser.place_moving.?
    target, on_bookmark := bookmark_row_under_mouse(pearuser, len(rows))
    if !is_moving || !on_bookmark || .LEFT not_in pearuser.ctx.mouse_down_bits {
        return
    }
    from := moving + 1
    held := rows[from]
    if target > from {
        copy(rows[from:target], rows[from + 1:target + 1])
    } else {
        copy(rows[target + 1:from + 1], rows[target:from])
    }
    rows[target] = held
}

// A bookmark held moves to the bookmark row it is let go on.
@(private = "file")
places_move_take :: proc(pearuser: ^Pearuser, count: int) {
    places := &pearuser.places
    bookmarks := len(pearuser.configuration.bookmarks)
    target, on_bookmark := bookmark_row_under_mouse(pearuser, count)
    moving, is_moving := pearuser.place_moving.?
    switch {
    case places.held && !is_moving:
        if places.cursor >= 1 && places.cursor <= bookmarks {
            pearuser.place_moving = places.cursor - 1
        }
    case !places.held && is_moving:
        pearuser.place_moving = nil
        if on_bookmark && target - 1 != moving {
            quoted, quotable := libterminal.quote(home_expand(pearuser.configuration.bookmarks[moving]))
            if quotable {
                line_start(pearuser, fmt.tprintf("move_bookmark %s %d", quoted, target))
            }
        }
    }
}

Place_Folder :: distinct string
Place_Drive :: distinct int  // into drives.devices

Place_Separator :: struct {}

Place_Row :: union #no_nil {
    Place_Folder,
    Place_Drive,
    Place_Separator,
}

// Temp-allocated.
places_rows :: proc(pearuser: ^Pearuser) -> []Place_Row {
    rows := make([dynamic]Place_Row, context.temp_allocator)
    append(&rows, Place_Folder(os.get_env("HOME", context.temp_allocator)))
    for bookmark in pearuser.configuration.bookmarks {
        append(&rows, Place_Folder(home_expand(bookmark)))
    }
    drives := drives_shown(&pearuser.drives)
    if len(drives) > 0 {
        append(&rows, Place_Separator{})
    }
    for index in drives {
        append(&rows, Place_Drive(index))
    }
    return rows[:]
}

@(private = "file")
places_draw :: proc(pearuser: ^Pearuser) {
    rows := places_rows(pearuser)
    places := &pearuser.places
    places.keys = .Focused
    clicked := places.clicked
    places_preview(pearuser, rows)
    result := ui.list(pearuser, &pearuser.places, len(rows), rows, proc(app: ^ui.App, rows: []Place_Row, index: int) -> ui.Item {
        switch row in rows[index] {
        case Place_Folder:
            label := index == 0 ? home_shorten(string(row)) : fmt.tprintf("../%s", filepath.base(string(row)))
            return {icon = ui.Icon_Path(string(row)), label = label}
        case Place_Drive:
            return {label = drive_label(&(^Pearuser)(app).drives, int(row))}
        case Place_Separator:
            return {label = "── drives"}
        }
        return {}
    })
    places_move_take(pearuser, len(rows))
    if index, doubled := places.right_doubled.?; doubled {
        if drive, is_drive := rows[index].(Place_Drive); is_drive {
            if problem, ejected := drive_eject(pearuser, pearuser.drives.devices[drive].path); !ejected {
                say(pearuser, problem)
            }
        }
    }
    if len(rows) == 0 {
        return
    }
    switch row in rows[places.cursor] {
    case Place_Folder:
        if .SUBMIT in result {
            folder_open(pearuser, string(row))
        }
    case Place_Drive:
        if .SUBMIT in result {
            drive_enter(pearuser, int(row))
        } else if places.clicked != clicked {
            say(pearuser, drive_describe(&pearuser.drives, int(row)))
        }
    case Place_Separator:
    }
}

