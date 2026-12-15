package ui

import "core:mem"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"

// Folders watched by inotify on its own thread: any change in one sets changed and runs a tick,
// which takes it. A config file is watched by its folder, since editors replace files by renaming.
Watch :: struct {
    events:  linux.Fd,
    stop:    linux.Fd,  // an eventfd; written by watch_close
    changed: bool,
    thread:  ^thread.Thread,
}

watch_open :: proc(watch: ^Watch) {
    events, failed := linux.inotify_init1({.CLOEXEC})
    stop, stop_failed := linux.eventfd(0, {.CLOEXEC})
    if failed != .NONE || stop_failed != .NONE {
        if failed == .NONE {
            linux.close(events)
        }
        if stop_failed == .NONE {
            linux.close(stop)
        }
        watch.events = -1
        return
    }
    watch.events, watch.stop = events, stop
    watch.thread = thread.create_and_start_with_poly_data(watch, watch_loop)
}

watch_close :: proc(watch: ^Watch) {
    if watch.events < 0 {
        return
    }
    one := u64(1)
    linux.write(watch.stop, mem.ptr_to_bytes(&one))
    thread.join(watch.thread)
    thread.destroy(watch.thread)
    linux.close(watch.events)
    linux.close(watch.stop)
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
watch_loop :: proc(watch: ^Watch) {
    for {
        waiting := [2]linux.Poll_Fd{{fd = watch.events, events = {.IN}}, {fd = watch.stop, events = {.IN}}}
        if _, failed := linux.poll(waiting[:], -1); failed == .EINTR {
            continue
        }
        if waiting[1].revents != {} {
            return
        }
        buffer: [4096]u8
        if count, _ := linux.read(watch.events, buffer[:]); count <= 0 {
            return
        }
        sync.atomic_store(&watch.changed, true)
        wake()
    }
}
