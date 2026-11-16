package sc2st

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import kipp "../libkipp"
import ui "../libsc2ui"

// kippsrv's lines, read on a reader thread and handed to the tick.
Source :: struct {
    client:    kipp.Client,  // the reader thread's alone
    lock:      sync.Mutex,
    lines:     [dynamic]string,  // received, not yet taken; under lock
    connected: bool,  // under lock
}

source_open :: proc(source: ^Source) {
    source.client = kipp.client_make(fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)))
    ui.reader_start(source, source_wait)
}

// On the reader thread: connects, then blocks until lines come or the connection is lost.
source_wait :: proc(source: ^Source) -> bool {
    client := &source.client
    if client.socket < 0 {
        for !kipp.connect(client) {
            time.sleep(client.backoff)
        }
    } else {
        kipp.receive(client)
    }
    sync.guard(&source.lock)
    for line in kipp.line_next(client) {
        append(&source.lines, strings.clone(line))
    }
    source.connected = client.socket >= 0
    return true
}

// (hole sc2st-facts :tags sc2st :sev gap) kippsrv's lines are taken and dropped; no workspaces, windows or system rows.
// True while connected to kippsrv.
source_read :: proc(source: ^Source) -> bool {
    sync.guard(&source.lock)
    for line in source.lines {
        delete(line)
    }
    clear(&source.lines)
    return source.connected
}
