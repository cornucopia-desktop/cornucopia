package main

import "core:fmt"
import "core:os"
import "core:sys/linux"
import "core:strings"

lock_held: bool

// Only the plumer holding the lock runs binds. Tried again on each bind, so a typing-only
// plumer takes over when the holder exits.
lock_take :: proc() -> bool {
    if lock_held {
        return true
    }
    path := fmt.tprintf("%s/plumer.lock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    handle, error := linux.open(strings.clone_to_cstring(path, context.temp_allocator), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
    if error != .NONE {
        return false
    }
    if linux.flock(handle, {.EX, .NB}) != .NONE {
        linux.close(handle)
        return false
    }
    lock_held = true
    return true
}
