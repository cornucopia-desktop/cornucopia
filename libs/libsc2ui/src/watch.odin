package ui

import "core:strings"
import "core:sync"
import "core:sys/linux"

// Folders watched by inotify on a reader: any change in one sets changed and runs a tick, which
// takes it. A config file is watched by its folder, since editors replace files by renaming.
Watch :: struct {
    events:  linux.Fd,
    changed: bool,
}

watch_open :: proc(watch: ^Watch) {
    events, failed := linux.inotify_init1({.CLOEXEC})
    if failed != .NONE {
        watch.events = -1
        return
    }
    watch.events = events
    reader_start(watch, watch_wait)
}

// A folder that is missing or already watched is passed over.
watch_add :: proc(watch: ^Watch, directory: string) {
    if watch.events >= 0 {
        // (hole cstring-buffer) directory cloned to a temp cstring per watch; a stack [PATH_CAPACITY]u8.
        path := strings.clone_to_cstring(directory, context.temp_allocator)
        linux.inotify_add_watch(watch.events, path, {.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE})
    }
}

// True once for each batch of changes since the last take.
watch_take :: proc(watch: ^Watch) -> bool {
    return sync.atomic_exchange(&watch.changed, false)
}

@(private = "file")
watch_wait :: proc(watch: ^Watch) -> bool {
    buffer: [4096]u8
    if count, _ := linux.read(watch.events, buffer[:]); count <= 0 {
        return false
    }
    sync.atomic_store(&watch.changed, true)
    return true
}
