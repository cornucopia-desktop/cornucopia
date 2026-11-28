package bar

import "core:strings"
import "core:sync"
import "core:time"
import kipp "figlibs:libkipp/src"
import ui "figlibs:libsc2ui/src"

// kippsrv's facts, kept by topic: read on a reader thread, applied at the tick. The tick sends
// requests on the same client, so the socket changes only under lock.
Source :: struct {
    client: kipp.Client,
    lock:   sync.Mutex,
    lines:  [dynamic]string,       // received, not yet applied; under lock
    fresh:  bool,                  // connected since the last take, so the facts start over; under lock
    facts:  map[string]string,     // topic -> payload; the tick's own
}

SUBSCRIPTIONS :: [?]string{"tag/*", "client/*", "focus", "notif/*", "tray/*", "weather/now"}

source_open :: proc(source: ^Source, path: string) {
    source.client = kipp.client_make(path, "figshell-bar")
    for pattern in SUBSCRIPTIONS {
        kipp.subscribe(&source.client, pattern)  // kept, and sent on each connect
    }
    ui.reader_start(source, source_wait)
}

// On the reader thread: connects, then blocks until lines come or the connection is lost.
@(private = "file")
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
    source.fresh = true
    return true
}

// From the tick: applies what came since the last take.
source_take :: proc(source: ^Source) {
    sync.guard(&source.lock)
    if source.fresh {
        for topic, payload in source.facts {
            delete(topic)
            delete(payload)
        }
        clear(&source.facts)
        source.fresh = false
    }
    for line in source.lines {
        message := kipp.parse(line)
        switch message.verb {
        case "retain":
            fact_forget(&source.facts, message.topic)
            source.facts[strings.clone(message.topic)] = strings.clone(message.payload)
        case "delete":
            fact_forget(&source.facts, message.topic)
        }
        delete(line)
    }
    clear(&source.lines)
}

@(private = "file")
fact_forget :: proc(facts: ^map[string]string, topic: string) {
    if topic in facts {
        key, payload := delete_key(facts, topic)
        delete(key)
        delete(payload)
    }
}

// From the tick: a request through kippsrv. Nothing waits for its answer.
source_publish :: proc(source: ^Source, topic: string, fields: ..string) {
    sync.guard(&source.lock)
    kipp.publish(&source.client, topic, ..fields)
}
