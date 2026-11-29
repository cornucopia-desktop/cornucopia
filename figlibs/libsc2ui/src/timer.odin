package ui

import "core:sync"
import "core:sys/linux"
import "core:time"

// A one-shot timerfd on a reader: once due it sets due and runs a tick, which takes it. Setting it
// again before then moves it. No timerfd: none was given, so it is never due.
Timer :: struct {
    events: Maybe(linux.Fd),
    due:    bool,
}

timer_open :: proc(timer: ^Timer) -> (opened: bool) {
    events, failed := linux.timerfd_create(.MONOTONIC, {.CLOEXEC})
    if failed != .NONE {
        return false
    }
    timer.events = events
    reader_start(timer, timer_wait)
    return true
}

// Due once after, from now.
timer_set :: proc(timer: ^Timer, after: time.Duration) {
    events, opened := timer.events.?
    if !opened {
        return
    }
    nanoseconds := max(i64(after), 1)  // a zero value would disarm it
    spec := linux.ITimer_Spec{value = {time_sec = uint(nanoseconds / 1e9), time_nsec = uint(nanoseconds % 1e9)}}
    linux.timerfd_settime(events, {}, &spec, nil)
}

// True once for each time it came due since the last take.
timer_take :: proc(timer: ^Timer) -> bool {
    return sync.atomic_exchange(&timer.due, false)
}

@(private = "file")
timer_wait :: proc(timer: ^Timer) -> bool {
    expirations: u64
    if count, _ := linux.read(timer.events.?, ([^]u8)(&expirations)[:8]); count != 8 {
        return false
    }
    sync.atomic_store(&timer.due, true)
    return true
}
