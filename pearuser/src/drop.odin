// Files dragged over pearuser: the tab under the drag shows, so files move between tabs, and a
// drop goes into the folder under it: a listing's folder row, else its folder, or a listing
// tab's in the tab row. Thunar's rule: the same file system moves, another copies; ctrl copies,
// shift moves.
package pearuser

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "listing"

// A tab's place in the tab row, as last drawn.
Tab_Button :: struct {
    rect:  mu.Rect,
    index: Tab_Index,
}

// Each frame, before drawing: what it knows of where things are is the last frame's.
drops_take :: proc(pearuser: ^Pearuser) {
    preference := ui.Drop_Action.None
    if place, over := ui.drag_over(pearuser); over {
        if index, on_tab := tab_button_at(pearuser, place); on_tab {
            pearuser.shown = index
        }
        if _, takes := drop_folder_at(pearuser, place); takes {
            preference = .Move
        }
        pearuser.drop_preference = preference
    }
    ui.drop_preference_set(pearuser, preference)
    drop, dropped := ui.drop_take(pearuser)
    if !dropped {
        return
    }
    folder, takes := drop_folder_at(pearuser, drop.place)
    if !takes {
        return
    }
    moving := make([dynamic]string, context.temp_allocator)
    copying := make([dynamic]string, context.temp_allocator)
    for path in drop.paths {
        if parent, _ := filepath.split(path); strings.trim_suffix(parent, "/") == strings.trim_suffix(folder, "/") {
            continue  // already there
        }
        append(drop_moves(pearuser, drop, path, folder) ? &moving : &copying, path)
    }
    drop_run(pearuser, "move", moving[:], folder)
    drop_run(pearuser, "copy", copying[:], folder)
}

// Under a tab in the tab row, its folder if it is a listing; in the area, the shown listing's.
@(private = "file")
drop_folder_at :: proc(pearuser: ^Pearuser, place: mu.Vec2) -> (folder: string, takes: bool) {
    if index, on_tab := tab_button_at(pearuser, place); on_tab {
        shown := (&pearuser.tabs[index].body.(listing.Listing)) or_return
        return shown.directory, listing.takes_drops(shown)
    }
    area := pearuser.area_drawn
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab || place.x < area.x || place.x >= area.x + area.w || place.y < area.y || place.y >= area.y + area.h {
        return
    }
    shown := (&pearuser.tabs[index].body.(listing.Listing)) or_return
    return listing.folder_at(shown, place)
}

@(private = "file")
tab_button_at :: proc(pearuser: ^Pearuser, place: mu.Vec2) -> (index: Tab_Index, on_tab: bool) {
    for button in pearuser.tab_buttons {
        rect := button.rect
        if place.x >= rect.x && place.x < rect.x + rect.w && place.y >= rect.y && place.y < rect.y + rect.h && int(button.index) < len(pearuser.tabs) {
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

// The op's line, run as a bind runs one: it never overwrites, and says where they went.
@(private = "file")
drop_run :: proc(pearuser: ^Pearuser, op: string, paths: []string, folder: string) {
    if len(paths) == 0 {
        return
    }
    words := make([dynamic]string, context.temp_allocator)
    append(&words, op)
    for path in paths {
        quoted, quotable := libterminal.quote(path)
        if !quotable {
            say(pearuser, fmt.tprintf("not dropped: %q has a control character in it", path))
            return
        }
        append(&words, quoted)
    }
    quoted_folder, _ := libterminal.quote(folder)
    append(&words, quoted_folder)
    line_start(pearuser, strings.join(words[:], " ", context.temp_allocator))
}
