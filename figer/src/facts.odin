// kippsrv's facts, for the homes that show the desktop's state: notif, tray and weather. The
// running figer holds the figer fact and takes figer/request, so there is one.
package figer

import "core:fmt"
import "core:os"
import "core:sync"
import "core:sys/posix"
import "core:time"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"

KIPPSRV_PATTERNS :: [?]string{"notif/*", "tray/*", "weather/*", "figer/request"}
ASK_WAIT :: 500 * time.Millisecond

kippsrv: kipp.Facts
kippsrv_takes := 1  // goes up when the facts can have changed, so rows made from them are made again

kippsrv_start :: proc() {
    patterns := KIPPSRV_PATTERNS
    kipp.facts_open(&kippsrv, kippsrv_path(), "figer", patterns[:])
    kipp.will_set(&kippsrv.client, "delete\tfiger")
    kipp.hold(&kippsrv.client, "figer", fmt.tprintf("pid=%d", posix.getpid()))
    ui.reader_start(&kippsrv, kipp.facts_wait)
}

// Hands the query to the running figer, when kippsrv holds the figer fact; true when one took it.
// Its own name, as kippsrv closes the first of two connections with one name.
figer_ask :: proc(query: string) -> bool {
    client := kipp.client_make(kippsrv_path(), fmt.tprintf("figer_ask_%d", posix.getpid()))
    if !kipp.connect(&client) {
        return false
    }
    defer kipp.disconnect(&client)
    kipp.subscribe(&client, "figer")
    started := time.tick_now()
    running := false
    for {
        line, found := kipp.line_next(&client)
        if !found {
            left := ASK_WAIT - time.tick_since(started)
            waiting := posix.pollfd{fd = client.socket, events = {.IN}}
            if left <= 0 || posix.poll(&waiting, 1, i32(time.duration_milliseconds(left))) <= 0 || !kipp.receive(&client) {
                return false
            }
            continue
        }
        message := kipp.parse(line)
        switch message.verb {
        case "retain":
            running ||= message.topic == "figer"
        case "sync":
            return running && kipp.publish(&client, "figer/request", fmt.tprintf("query=%s", query))
        }
    }
}

@(private = "file")
kippsrv_path :: proc() -> string {
    return fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
}

// From the tick: what came since the last; false when nothing did.
kippsrv_take :: proc() -> bool {
    if !kippsrv_waiting() {
        return false
    }
    kipp.facts_take(&kippsrv)
    kippsrv_takes += 1
    return true
}

@(private = "file")
kippsrv_waiting :: proc() -> bool {
    sync.guard(&kippsrv.lock)
    return kippsrv.fresh || len(kippsrv.lines) > 0
}

kippsrv_publish :: proc(topic: string, fields: ..string) -> bool {
    return kipp.facts_publish(&kippsrv, topic, ..fields)
}
