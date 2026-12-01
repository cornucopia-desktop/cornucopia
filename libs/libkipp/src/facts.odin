package kipp

import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"

// kippsrv's facts, kept by topic: read on a reader thread, applied at the tick. Only the reader
// connects and closes, under lock; the tick sends under lock, and on a failed send shuts the socket
// down, which wakes the reader's read to close it.
Facts :: struct {
    client: Client,
    lock:   sync.Mutex,
    lines:  [dynamic]string,       // received, not yet applied; under lock
    fresh:  bool,                  // connected since the last take, so the facts start over; under lock
    facts:  map[string]string,     // topic -> payload; the tick's own
    events: [dynamic]Message,      // the publishes of the last take; the tick's own
}

// The patterns are kept, and sent on each connect. A thread then runs facts_wait over and over.
facts_open :: proc(facts: ^Facts, path, name: string, patterns: []string) {
    facts.client = client_make(path, name)
    for pattern in patterns {
        subscribe(&facts.client, pattern)
    }
}

// On the reader thread: connects, then blocks until lines come or the connection is lost.
facts_wait :: proc(facts: ^Facts) -> bool {
    client := &facts.client
    if client.socket < 0 {
        for !facts_connect(facts) {
            time.sleep(client.backoff)
        }
    } else if !receive(client) {
        sync.guard(&facts.lock)
        disconnect(client)
    }
    sync.guard(&facts.lock)
    for line in line_next(client) {
        append(&facts.lines, strings.clone(line))
    }
    return true
}

@(private = "file")
facts_connect :: proc(facts: ^Facts) -> bool {
    sync.guard(&facts.lock)
    if !connect(&facts.client) {
        return false
    }
    facts.fresh = true
    return true
}

// From the tick: applies what came since the last take.
facts_take :: proc(facts: ^Facts) {
    sync.guard(&facts.lock)
    for event in facts.events {
        delete(event.topic)
        delete(event.payload)
    }
    clear(&facts.events)
    if facts.fresh {
        for topic, payload in facts.facts {
            delete(topic)
            delete(payload)
        }
        clear(&facts.facts)
        facts.fresh = false
    }
    for line in facts.lines {
        message := parse(line)
        switch message.verb {
        case "retain":
            fact_forget(&facts.facts, message.topic)
            facts.facts[strings.clone(message.topic)] = strings.clone(message.payload)
        case "delete":
            fact_forget(&facts.facts, message.topic)
        case "publish":
            append(&facts.events, Message{"publish", strings.clone(message.topic), strings.clone(message.payload)})
        }
        delete(line)
    }
    clear(&facts.lines)
}

@(private = "file")
fact_forget :: proc(facts: ^map[string]string, topic: string) {
    if topic in facts {
        key, payload := delete_key(facts, topic)
        delete(key)
        delete(payload)
    }
}

// From the tick: a request through kippsrv. Nothing waits for its answer; false while not connected.
facts_publish :: proc(facts: ^Facts, topic: string, fields: ..string) -> bool {
    sync.guard(&facts.lock)
    client := &facts.client
    line := line_make("publish", topic, ..fields) or_return
    if client.socket < 0 {
        return false
    }
    if !send_line(client, line) {
        posix.shutdown(client.socket, .RDWR)
        return false
    }
    return true
}
