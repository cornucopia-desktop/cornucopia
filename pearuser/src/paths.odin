// Paths as a person types them: ~ for home, relative to a folder, spaces around.
package pearuser

import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"

// ~ is home. Temp-allocated.
home_expand :: proc(path: string) -> string {
    if path == "~" || strings.has_prefix(path, "~/") {
        return strings.concatenate({os.get_env("HOME", context.temp_allocator), path[1:]}, context.temp_allocator)
    }
    return path
}

// Home as ~. Temp-allocated.
home_shorten :: proc(path: string) -> string {
    home := os.get_env("HOME", context.temp_allocator)
    if home != "" && (path == home || strings.has_prefix(path, strings.concatenate({home, "/"}, context.temp_allocator))) {
        return strings.concatenate({"~", path[len(home):]}, context.temp_allocator)
    }
    return path
}

// Where a line's bash runs and its relative paths start: the shown tab's folder. The workspace
// terminal's, and that of the grammar tab, which has none, is the workspace. Temp-allocated.
// (hole host-lines) the shown tab's folder; a host hook, pome's being its text's folder.
line_folder :: proc(pearuser: ^Pearuser) -> string {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if folder, has_folder := tab_folder(&pearuser.tabs[index]); has_folder {
            return folder
        }
    }
    return ui.path_string(&pearuser.workspace)
}

// A path in a line: a relative one is under line_folder. Temp-allocated.
line_path_resolve :: proc(pearuser: ^Pearuser, path: string) -> string {
    return path_resolve(path, line_folder(pearuser))
}

// ~ is home; a relative path is under folder. Temp-allocated.
path_resolve :: proc(path, folder: string) -> string {
    expanded := home_expand(path)
    if filepath.is_abs(expanded) {
        return expanded
    }
    return filepath.join({folder, expanded}, context.temp_allocator) or_else expanded
}
