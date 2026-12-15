package ui

import "core:sync"
import "core:thread"
import "sc2"

@(private = "file")
WINDOWS_MAX :: 64  // libsc2's own cap on open screens

// The screens wake ticks, from any thread; a slot is nil when free.
@(private = "file")
wake_screens: [WINDOWS_MAX]^sc2.Screen

@(private)
wake_add :: proc(screen: ^sc2.Screen) {
    for &slot in wake_screens {
        if _, ok := sync.atomic_compare_exchange_strong(&slot, nil, screen); ok {
            return
        }
    }
}

@(private)
wake_remove :: proc(screen: ^sc2.Screen) {
    for &slot in wake_screens {
        sync.atomic_compare_exchange_strong(&slot, screen, nil)
    }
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

// Runs one tick in every window, since what woke may show in any; any thread may call it. A
// window with nothing new to draw commits nothing.
wake :: proc "c" () {
    for &slot in wake_screens {
        if screen := sync.atomic_load(&slot); screen != nil {
            sc2.wake(screen)
        }
    }
}
