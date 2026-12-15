// A run's temp folder, for files extracted from archives: one folder under XDG_RUNTIME_DIR,
// flocked while the run lasts. A start removes those whose lock is free: their run is gone, killed
// or crashed, and never removed its own.
package temp_folder

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"

Temp_Folder :: struct {
    // (hole path-fixed) path cloned; a Path.
    path: string,
    lock: linux.Fd,  // flocked until the folder is removed
}

@(private = "file")
PRIVATE_FOLDER :: linux.Mode{.IRUSR, .IWUSR, .IXUSR}

@(private = "file")
OTHERS_ACCESS :: linux.Mode{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}

// Made new, once the folders of runs that are gone are removed.
make :: proc() -> (folder: Temp_Folder, problem: os.Error) {
    root := temp_root_make() or_return
    temp_folders_sweep(root)
    for _ in 0 ..< 8 {
        path := os.make_directory_temp(root, "*", context.allocator) or_return
        if lock, held := folder_lock(path); held {
            return {path, lock}, nil
        }
        delete(path)  // another start's sweep took it between the make and the lock
    }
    return {}, .Exist
}

remove :: proc(folder: Temp_Folder) {
    os.remove_all(folder.path)
    linux.close(folder.lock)
    delete(folder.path)
}

// XDG_RUNTIME_DIR/pearuser, else /tmp/pearuser-UID. Refused unless a folder this user alone can
// open. Temp-allocated.
@(private = "file")
temp_root_make :: proc() -> (root: string, problem: os.Error) {
    runtime_folder := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
    if strings.has_prefix(runtime_folder, "/") {
        root = filepath.join({runtime_folder, "pearuser"}, context.temp_allocator) or_return
    } else {
        root = fmt.tprintf("/tmp/pearuser-%d", linux.getuid())
    }
    root_name := strings.clone_to_cstring(root, context.temp_allocator)
    if made := linux.mkdir(root_name, PRIVATE_FOLDER); made != .NONE && made != .EEXIST {
        return "", made
    }
    status: linux.Stat
    if stated := linux.lstat(root_name, &status); stated != .NONE {
        return "", stated
    }
    if !linux.S_ISDIR(status.mode) || status.uid != linux.getuid() || status.mode & OTHERS_ACCESS != {} {
        return "", .Invalid_Dir
    }
    return root, nil
}

// Each folder under root whose lock is free is removed.
@(private = "file")
temp_folders_sweep :: proc(root: string) {
    entries, problem := os.read_all_directory_by_path(root, context.temp_allocator)
    if problem != nil {
        return
    }
    for entry in entries {
        if entry.type != .Directory {
            continue
        }
        if lock, held := folder_lock(entry.fullpath); held {
            os.remove_all(entry.fullpath)
            linux.close(lock)
        }
    }
}

// path flocked, unless another run holds it. A folder removed while it was opened is not held.
@(private = "file")
folder_lock :: proc(path: string) -> (lock: linux.Fd, held: bool) {
    name := strings.clone_to_cstring(path, context.temp_allocator)
    opened, problem := linux.open(name, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
    if problem != .NONE {
        return
    }
    if linux.flock(opened, {.EX, .NB}) != .NONE {
        linux.close(opened)
        return
    }
    locked, named: linux.Stat
    if linux.fstat(opened, &locked) != .NONE || linux.lstat(name, &named) != .NONE || locked.dev != named.dev || locked.ino != named.ino {
        linux.close(opened)
        return
    }
    return opened, true
}
