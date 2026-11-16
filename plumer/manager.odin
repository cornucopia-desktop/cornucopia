package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import kipp "../libkipp"

Manager :: struct {
    client:       kipp.Client,
    reference:    string, // the one WM_LINE out, "" when none
    counter:      int,
    drawer_shown: bool,
}

manager: Manager

manager_connect :: proc() {
    directory := os.get_env("ORANGERDIR", context.temp_allocator)
    if directory == "" {
        directory = fmt.tprintf("%s/oranger", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    }
    manager.client = kipp.client_make(fmt.tprintf("%s/kipp", directory))
    kipp.connect(&manager.client)
}

// Sends one step; the answer comes back through step_answered. "" when it went out.
manager_send :: proc(step: string) -> (problem: string) {
    if manager.client.socket < 0 {
        return "oranger gone"
    }
    manager.counter += 1
    reference := fmt.tprintf("p%d.%d", posix.getpid(), manager.counter)
    flat, _ := strings.replace_all(step, "\t", " ", context.temp_allocator)
    if !kipp.send(&manager.client, fmt.tprintf("WM_LINE\tref=%s\tstep=%s", reference, flat)) {
        return "step too long for oranger"
    }
    manager.reference = strings.clone(reference)
    return ""
}

// The drawer surfaces on a failure, and on nothing else. Sent with no ref, so no answer matches.
manager_show_drawer :: proc() {
    if !manager.drawer_shown {
        kipp.send(&manager.client, "WM_LINE\tstep=:show bottom")
    }
}

manager_input :: proc() {
    if !kipp.receive(&manager.client) {
        kipp.disconnect(&manager.client)
        manager_lost()
        return
    }
    for line in kipp.line_next(&manager.client) {
        manager_line(line)
    }
}

@(private = "file")
manager_lost :: proc() {
    manager.drawer_shown = false
    if manager.reference != "" {
        delete(manager.reference)
        manager.reference = ""
        step_answered(1, "plumer: oranger gone")
    }
}

@(private = "file")
manager_line :: proc(line: string) {
    message := kipp.parse(line)
    switch message.kind {
    case "key":
        // line= is last and runs to the end of the line, `=` and all.
        if _, found, bound := strings.partition(line, "\tline="); found != "" && lock_take() {
            line_queue(strings.clone(bound))
        }
    case "drop":
        if message.subject == "slot\tbottom" {
            manager.drawer_shown = false
        }
    case "slot":
        if message.subject == "bottom" {
            manager.drawer_shown = kipp.attribute(message.attributes, "shown") == "1"
        }
    case "wm_done", "error":
        if manager.reference == "" || kipp.attribute(message.attributes, "ref") != manager.reference {
            return
        }
        delete(manager.reference)
        manager.reference = ""
        switch {
        case message.kind == "error":
            step_answered(1, fmt.tprintf("plumer: %s", kipp.attribute(message.attributes, "msg")))
        case lookup_waiting():
            lookup_answered(kipp.attribute(message.attributes, "pid"))
        case:
            step_answered(0)
        }
    }
}
