package ui

import "core:sync"
import "core:thread"
import "sc2"

// The screen wake ticks, from any thread; nil outside run.
// (hole wake-per-window :tags ui :sev gap) one wake_screen per process; readers, thumbnail workers, fields and apps' ui.wake() cannot say which window to tick.
@(private = "file")
wake_screen: ^sc2.Screen

@(private)
wake_screen_set :: proc(screen: ^sc2.Screen) {
    sync.atomic_store(&wake_screen, screen)
}

// The one way to wait outside sc2: a thread runs wait over and over, each true runs a tick,
// false runs one last tick and ends the thread. wait hands its results to the tick under its own sync.
reader_start :: proc(data: ^$T, wait: proc(data: ^T) -> bool) {
    thread.create_and_start_with_poly_data2(data, wait, reader_loop, self_cleanup = true)
}

@(private = "file")
reader_loop :: proc(data: ^$T, wait: proc(data: ^T) -> bool) {
    for wait(data) {
        free_all(context.temp_allocator)
        wake()
    }
    wake()
}

// Runs one tick; any thread may call it.
wake :: proc "c" () {
    if screen := sync.atomic_load(&wake_screen); screen != nil {
        sc2.wake(screen)
    }
}
