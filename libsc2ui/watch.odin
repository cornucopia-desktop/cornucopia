package ui

import "core:strings"
import "core:sync"
import "core:sys/linux"

// A folder watched by inotify on a reader: any change in it sets changed and runs a tick, which
// takes it. A config file is watched by its folder, since editors replace files by renaming.
Watch :: struct {
    events:  linux.Fd,
    changed: bool,
}

watch_open :: proc(watch: ^Watch, directory: string) {
    events, failed := linux.inotify_init1({})
    if failed != .NONE {
        return
    }
    path := strings.clone_to_cstring(directory, context.temp_allocator)
    if _, failed = linux.inotify_add_watch(events, path, {.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE}); failed != .NONE {
        linux.close(events)
        return
    }
    watch.events = events
    reader_start(watch, watch_wait)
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
