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

// A path written to a sink. Temp-allocated.
path_read :: proc(value: string) -> string {
    return home_expand(strings.trim_space(value))
}

// A path in a line: one starting at . or .. is under the shown tab's folder, as in `pick .`; any
// other relative path is under the workspace. Temp-allocated.
line_path_resolve :: proc(pearuser: ^Pearuser, path: string) -> (resolved, problem: string, ok: bool) {
    if path != "." && path != ".." && !strings.has_prefix(path, "./") && !strings.has_prefix(path, "../") {
        return path_resolve(path, pearuser.workspace), "", true
    }
    folder, folder_problem, has_folder := folder_read(pearuser)
    if !has_folder {
        return "", folder_problem, false
    }
    return path_resolve(path, folder), "", true
}

// path relative to folder when it is inside it, else path as it is. Temp-allocated.
path_within :: proc(path, folder: string) -> string {
    relative, problem := filepath.rel(folder, path, context.temp_allocator)
    if problem != .None || relative == ".." || strings.has_prefix(relative, "../") {
        return path
    }
    return relative
}

// ~ is home; a relative path is under folder. Temp-allocated.
path_resolve :: proc(path, folder: string) -> string {
    expanded := home_expand(path)
    if filepath.is_abs(expanded) {
        return expanded
    }
    return filepath.join({folder, expanded}, context.temp_allocator) or_else expanded
}
