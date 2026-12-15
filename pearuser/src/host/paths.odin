// Paths as a person types them: ~ for home, relative to a folder, spaces around.
package host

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

// A path in a line: a relative one is under the app's folder for lines. Temp-allocated.
line_path_resolve :: proc(host: ^Host, path: string) -> string {
    return path_resolve(path, host.hooks.folder(host))
}

// ~ is home; a relative path is under folder. Temp-allocated.
path_resolve :: proc(path, folder: string) -> string {
    expanded := home_expand(path)
    if filepath.is_abs(expanded) {
        return expanded
    }
    return filepath.join({folder, expanded}, context.temp_allocator) or_else expanded
}
