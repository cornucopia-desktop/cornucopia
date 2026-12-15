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

// (workspace) in the conf: how a document's workspace is found.
Workspace_Finding :: struct {
    markers: []string,  // a folder holding one of these names is a workspace
    parents: []string,  // each child of these folders is a workspace
    skip:    []string,  // no folder named so, or inside one, is a workspace
}

// The folder a document's language servers are rooted within: its folder's workspace.
// Temp-allocated.
document_workspace :: proc(finding: Workspace_Finding, path: string) -> string {
    return folder_workspace(finding, filepath.dir(filepath.abs(path, context.temp_allocator) or_else path))
}

// The child of a parents folder that holds folder; else the nearest folder from it up with a
// marker, outside skip; else folder. Temp-allocated.
folder_workspace :: proc(finding: Workspace_Finding, folder: string) -> string {
    context.allocator = context.temp_allocator
    for parent in finding.parents {
        prefix := strings.concatenate({strings.trim_right(home_expand(parent), "/"), "/"})
        if strings.has_prefix(folder, prefix) {
            child, _, _ := strings.partition(folder[len(prefix):], "/")
            return strings.concatenate({prefix, child})
        }
    }
    above := folder
    for !marked_outside_skip(finding, above) {
        up := filepath.dir(above)
        if up == above || up == "" {
            return folder
        }
        above = up
    }
    return above
}

@(private = "file")
marked_outside_skip :: proc(finding: Workspace_Finding, folder: string) -> bool {
    return !skipped(finding.skip, folder) && marked(finding.markers, folder)
}

@(private = "file")
skipped :: proc(skip: []string, folder: string) -> bool {
    for name in strings.split(folder, "/") {
        for skipped in skip {
            if name == strings.trim_right(skipped, "/") {
                return true
            }
        }
    }
    return false
}

@(private = "file")
marked :: proc(markers: []string, folder: string) -> bool {
    for marker in markers {
        if os.exists(filepath.join({folder, marker}) or_else folder) {
            return true
        }
    }
    return false
}
