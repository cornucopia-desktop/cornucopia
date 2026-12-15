// Files dragged over pearuser: the tab under the drag shows, so files move between tabs, and a
// drop goes into the folder under it: a listing's folder row, else its folder, or a listing
// tab's in the tab row. Thunar's rule: the same file system moves, another copies; ctrl copies,
// shift moves. Folders dropped on places are bookmarked there, and nothing moves.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "listing"
import "host"

// A tab's place in the tab row, as last drawn.
Tab_Button :: struct {
    rect:  mu.Rect,
    index: Tab_Index,
}

// Where a drop goes: into a folder, or onto places.
Drop_Target :: union {
    Drop_Folder,
    Drop_Places,
}

Drop_Folder :: distinct string
Drop_Places :: struct {}

// Each frame, before drawing: what it knows of where things are is the last frame's.
drops_take :: proc(pearuser: ^Pearuser) {
    preference := ui.Drop_Action.None
    if place, over := ui.drag_over(pearuser); over {
        if index, on_tab := tab_button_at(pearuser, place); on_tab {
            pearuser.shown = index
        }
        switch _ in drop_target_at(pearuser, place) {
        case Drop_Folder:
            preference = .Move
        case Drop_Places:
            preference = .Copy  // nothing moves
        }
        pearuser.drop_preference = preference
    }
    ui.drop_preference_set(pearuser, preference)
    drop, dropped := ui.drop_take(pearuser)
    if !dropped {
        return
    }
    switch target in drop_target_at(pearuser, drop.place) {
    case Drop_Folder:
        drop_into(pearuser, drop, string(target))
    case Drop_Places:
        drop_bookmark(pearuser, drop.paths)
    }
}

// Each folder dropped becomes a place; files are left out.
@(private = "file")
drop_bookmark :: proc(pearuser: ^Pearuser, paths: []string) {
    folders := make([dynamic]string, context.temp_allocator)
    for path in paths {
        if os.is_dir(path) {
            append(&folders, path)
        }
    }
    if len(folders) < len(paths) {
        host.say(pearuser, "only folders become places")
    }
    drop_line_run(pearuser, "bookmark", folders[:])
}

@(private = "file")
drop_into :: proc(pearuser: ^Pearuser, drop: ui.Drop, folder: string) {
    moving := make([dynamic]string, context.temp_allocator)
    copying := make([dynamic]string, context.temp_allocator)
    for path in drop.paths {
        if parent, _ := filepath.split(path); strings.trim_suffix(parent, "/") == strings.trim_suffix(folder, "/") {
            continue  // already there
        }
        append(drop_moves(pearuser, drop, path, folder) ? &moving : &copying, path)
    }
    drop_line_run(pearuser, "move", moving[:], folder)
    drop_line_run(pearuser, "copy", copying[:], folder)
}

// Under a tab in the tab row, its folder if it is a listing; in the area, the shown listing's;
// in the sidebar while it shows places, places. Temp-allocated.
@(private = "file")
drop_target_at :: proc(pearuser: ^Pearuser, place: mu.Vec2) -> Drop_Target {
    if index, on_tab := tab_button_at(pearuser, place); on_tab {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing && listing.takes_drops(shown) {
            return Drop_Folder(strings.clone(ui.path_string(&shown.directory), context.temp_allocator))
        }
        return nil
    }
    if pearuser.sidebar == .Places && inside(pearuser.places.body, place) {
        return Drop_Places{}
    }
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab || !inside(pearuser.area_drawn, place) {
        return nil
    }
    shown, is_listing := &pearuser.tabs[index].body.(listing.Listing)
    if !is_listing {
        return nil
    }
    if folder, takes := listing.folder_at(shown, place); takes {
        return Drop_Folder(folder)
    }
    return nil
}

@(private = "file")
inside :: proc(rect: mu.Rect, place: mu.Vec2) -> bool {
    return place.x >= rect.x && place.x < rect.x + rect.w && place.y >= rect.y && place.y < rect.y + rect.h
}

@(private = "file")
tab_button_at :: proc(pearuser: ^Pearuser, place: mu.Vec2) -> (index: Tab_Index, on_tab: bool) {
    for button in pearuser.tab_buttons {
        if inside(button.rect, place) && int(button.index) < len(pearuser.tabs) {
            return button.index, true
        }
    }
    return
}

// ctrl copies and shift moves; keys pressed where pearuser has no keyboard reach it as the
// compositor's choice, when that is not what pearuser preferred. Else the same file system moves.
@(private = "file")
drop_moves :: proc(pearuser: ^Pearuser, drop: ui.Drop, path, folder: string) -> bool {
    keys := pearuser.ctx.key_down_bits
    switch {
    case .CTRL in keys:
        return false
    case .SHIFT in keys:
        return true
    case drop.action != pearuser.drop_preference:
        return drop.action == .Move
    }
    return same_file_system(path, folder)
}

@(private = "file")
same_file_system :: proc(path, folder: string) -> bool {
    path_status, folder_status: linux.Stat
    path_name := strings.clone_to_cstring(path, context.temp_allocator)
    folder_name := strings.clone_to_cstring(folder, context.temp_allocator)
    return linux.lstat(path_name, &path_status) == .NONE && linux.stat(folder_name, &folder_status) == .NONE && path_status.dev == folder_status.dev
}

// The op's line over paths, then the words after, run as a bind runs one.
@(private = "file")
drop_line_run :: proc(pearuser: ^Pearuser, op: string, paths: []string, after: ..string) {
    if len(paths) == 0 {
        return
    }
    words := make([dynamic]string, context.temp_allocator)
    append(&words, op)
    for path in paths {
        quoted, quotable := libterminal.quote(path)
        if !quotable {
            host.say(pearuser, fmt.tprintf("not dropped: %q has a control character in it", path))
            return
        }
        append(&words, quoted)
    }
    for word in after {
        quoted, _ := libterminal.quote(word)
        append(&words, quoted)
    }
    host.line_start(pearuser, strings.join(words[:], " ", context.temp_allocator))
}
