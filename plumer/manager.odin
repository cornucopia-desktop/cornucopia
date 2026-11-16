package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// The wire's limit on one line, newline included (docs/wire.md).
LINE_LIMIT :: 1024
BACKOFF_FIRST :: 100 * time.Millisecond
BACKOFF_LAST :: 2 * time.Second

Manager :: struct {
    socket:       posix.FD, // -1 while disconnected
    received:     [dynamic]u8, // a partial line, until its newline arrives
    reference:    string, // the one WM_LINE out, "" when none
    counter:      int,
    drawer_shown: bool,
    backoff:      time.Duration,
    attempted:    time.Time,
}

manager := Manager {
    socket  = -1,
    backoff = BACKOFF_FIRST,
}

manager_connect :: proc() {
    manager.attempted = time.now()
    directory := os.get_env("ORANGERDIR", context.temp_allocator)
    if directory == "" {
        directory = fmt.tprintf("%s/oranger", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    }
    path := fmt.tprintf("%s/kipp", directory)

    address := posix.sockaddr_un {
        sun_family = .UNIX,
    }
    copy(address.sun_path[:len(address.sun_path) - 1], path)
    socket := posix.socket(.UNIX, .STREAM)
    if socket >= 0 {
        posix.fcntl(socket, .SETFD, posix.FD_CLOEXEC)
        if posix.connect(socket, (^posix.sockaddr)(&address), size_of(address)) == .OK {
            manager.socket = socket
            manager.backoff = BACKOFF_FIRST
            return
        }
        posix.close(socket)
    }
    manager.backoff = min(manager.backoff * 2, BACKOFF_LAST)
}

// Sends one step; the answer comes back through step_answered. "" when it went out.
manager_send :: proc(step: string) -> (problem: string) {
    if manager.socket < 0 {
        return "oranger gone"
    }
    manager.counter += 1
    reference := fmt.tprintf("p%d.%d", posix.getpid(), manager.counter)
    flat, _ := strings.replace_all(step, "\t", " ", context.temp_allocator)
    if !manager_write(fmt.tprintf("WM_LINE\tref=%s\tstep=%s\n", reference, flat)) {
        return "step too long for oranger"
    }
    manager.reference = strings.clone(reference)
    return ""
}

// The drawer surfaces on a failure, and on nothing else. Sent with no ref, so no answer matches.
manager_show_drawer :: proc() {
    if !manager.drawer_shown && manager.socket >= 0 {
        manager_write("WM_LINE\tstep=:show bottom\n")
    }
}

@(private = "file")
manager_write :: proc(text: string) -> bool {
    if len(text) > LINE_LIMIT {
        return false
    }
    posix.send(manager.socket, raw_data(text), len(text), {.NOSIGNAL})
    return true
}

manager_input :: proc() {
    chunk: [4096]u8
    count := posix.read(manager.socket, &chunk[0], len(chunk))
    if count <= 0 {
        manager_lost()
        return
    }
    append(&manager.received, ..chunk[:count])
    for {
        end := strings.index_byte(string(manager.received[:]), '\n')
        if end < 0 {
            break
        }
        manager_line(string(manager.received[:end]))
        remove_range(&manager.received, 0, end + 1)
        if manager.socket < 0 {
            break
        }
    }
}

@(private = "file")
manager_lost :: proc() {
    posix.close(manager.socket)
    manager.socket = -1
    clear(&manager.received)
    manager.drawer_shown = false
    if manager.reference != "" {
        delete(manager.reference)
        manager.reference = ""
        step_answered(1, "plumer: oranger gone")
    }
}

// kipp framing: the kind, the subject up to the first field holding `=`, then key=value.
@(private = "file")
manager_line :: proc(text: string) {
    kind, _, rest := strings.partition(text, "\t")
    switch kind {
    case "key":
        // line= is last and runs to the end of the line, `=` and all.
        if _, found, bound := strings.partition(rest, "\tline="); found != "" && lock_take() {
            line_queue(strings.clone(bound))
        }
    case "drop":
        if rest == "slot\tbottom" {
            manager.drawer_shown = false
        }
    case "slot":
        subject, _, attributes := strings.partition(rest, "\t")
        if subject == "bottom" {
            manager.drawer_shown = attribute(attributes, "shown") == "1"
        }
    case "wm_done", "error":
        if manager.reference == "" || attribute(rest, "ref") != manager.reference {
            return
        }
        delete(manager.reference)
        manager.reference = ""
        switch {
        case kind == "error":
            step_answered(1, fmt.tprintf("plumer: %s", attribute(rest, "msg")))
        case lookup_waiting():
            lookup_answered(attribute(rest, "pid"))
        case:
            step_answered(0)
        }
    }
}

@(private = "file")
attribute :: proc(fields, key: string) -> string {
    rest := fields
    for field in strings.split_iterator(&rest, "\t") {
        name, equals, value := strings.partition(field, "=")
        if equals != "" && name == key {
            return value
        }
    }
    return ""
}
