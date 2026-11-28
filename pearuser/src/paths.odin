// Paths as a person types them: ~ for home, relative to a folder, spaces around.
package pearuser

import "core:os"
import "core:path/filepath"
import "core:strings"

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

// A path in a line: one starting at . or .. is under the shown tab's folder, as in `pick .`; any
// other relative path is under the workspace. Temp-allocated.
line_path_resolve :: proc(pearuser: ^Pearuser, path: string) -> (resolved, problem: string, ok: bool) {
    if path != "." && path != ".." && !strings.has_prefix(path, "./") && !strings.has_prefix(path, "../") {
        return path_resolve(path, pearuser.workspace), "", true
    }
    folder := pearuser.workspace
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        shown_folder, has_folder := tab_folder(&pearuser.tabs[index])
        if !has_folder {
            return "", "the shown tab has no folder", false
        }
        folder = shown_folder
    }
    return path_resolve(path, folder), "", true
}

// ~ is home; a relative path is under folder. Temp-allocated.
path_resolve :: proc(path, folder: string) -> string {
    expanded := home_expand(path)
    if filepath.is_abs(expanded) {
        return expanded
    }
    return filepath.join({folder, expanded}, context.temp_allocator) or_else expanded
}
