package sc2st

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import kipp "../libkipp"
import ui "../libsc2ui"

// kippsrv's lines, read on a reader thread and handed to the tick. The tick sends on the same
// client, so its socket changes only under lock.
Source :: struct {
    client: kipp.Client,
    lock:   sync.Mutex,
    lines:  [dynamic]string,  // received, not yet taken; under lock
    fresh:  bool,  // connected since the last take, so the facts start over; under lock
}

source_open :: proc(source: ^Source) {
    source.client = kipp.client_make(fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)))
    ui.reader_start(source, source_wait)
}

// On the reader thread: connects, then blocks until lines come or the connection is lost.
source_wait :: proc(source: ^Source) -> bool {
    client := &source.client
    if client.socket < 0 {
        for !source_connect(source) {
            time.sleep(client.backoff)
        }
    } else if !kipp.receive(client) {
        sync.guard(&source.lock)
        kipp.disconnect(client)
    }
    sync.guard(&source.lock)
    for line in kipp.line_next(client) {
        append(&source.lines, strings.clone(line))
    }
    return true
}

@(private = "file")
source_connect :: proc(source: ^Source) -> bool {
    sync.guard(&source.lock)
    if !kipp.connect(&source.client) {
        return false
    }
    for line in source.lines {
        delete(line)
    }
    clear(&source.lines)
    source.fresh = true
    return true
}

// From the tick: applies what came since the last take. True while connected.
source_take :: proc(source: ^Source, facts: ^Facts) -> bool {
    sync.guard(&source.lock)
    if source.fresh {
        facts_clear(facts)
        source.fresh = false
    }
    for line in source.lines {
        facts_apply(facts, line)
        delete(line)
    }
    clear(&source.lines)
    return source.client.socket >= 0
}

// From the tick: one step for oranger, through kippsrv. Its answer is not waited for.
source_step :: proc(source: ^Source, step: string) {
    sync.guard(&source.lock)
    kipp.send(&source.client, fmt.tprintf("WM_LINE\tstep=%s", step))
}
