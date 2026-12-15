package ui

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Written to a new file beside path, synced and renamed over it, so a crash leaves the old file or
// the new one whole. Through a symlink to where it points, so the link stays, and with the old
// file's mode; a new file's comes from the umask.
file_replace :: proc(path: string, bytes: []u8) -> os.Error {
    target := path
    // (hole cstring-buffer) path cloned to a temp cstring for realpath; a stack [PATH_CAPACITY]u8.
    if resolved := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator)); resolved != nil {
        target = strings.clone(string(resolved), context.temp_allocator)
        posix.free(rawptr(resolved))
    }
    staged := os.create_temp_file(os.dir(target), fmt.tprintf(".%s.*", os.base(target))) or_return
    staged_path := strings.clone(os.name(staged), context.temp_allocator)
    problem := file_fill(staged, target, bytes)
    if closed := os.close(staged); problem == nil {
        problem = closed
    }
    if problem == nil {
        problem = os.rename(staged_path, target)
    }
    if problem != nil {
        os.remove(staged_path)
    }
    return problem
}

file_replace_with_string :: proc(path, text: string) -> os.Error {
    return file_replace(path, transmute([]u8)text)
}

@(private = "file")
file_fill :: proc(staged: ^os.File, target: string, bytes: []u8) -> os.Error {
    os.write(staged, bytes) or_return
    if old, missing := os.stat(target, context.temp_allocator); missing == nil {
        os.fchmod(staged, old.mode) or_return
    }
    return os.sync(staged)
}
