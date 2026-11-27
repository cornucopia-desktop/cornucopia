package ui

import "base:runtime"
import "core:strconv"
import "core:sys/linux"
import "core:sys/posix"
import "core:thread"

// SC2_INPUT_FD: any write runs one tick of an idle app. -1 outside sc2host.
@(private = "file")
input_event: linux.Fd = -1

@(init, private = "file")
input_event_find :: proc "contextless" () {
    context = runtime.default_context()
    if value, ok := strconv.parse_int(string(posix.getenv("SC2_INPUT_FD"))); ok {
        input_event = linux.Fd(value)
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

// Runs one tick; any thread may call it.
wake :: proc() {
    if input_event >= 0 {
        one := u64(1)
        linux.write(input_event, ([^]u8)(&one)[:8])
    }
}
