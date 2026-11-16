package main

import "core:fmt"
import "core:strings"
import fields "../libsc2fields/odin"
import "../vendor/cl"

// `:send` is plumer's; every other `:x` goes to oranger, which reports the ones it lacks.
builtin_run :: proc(step: cl.Step) {
    text, problem := expand(step.text)
    if problem != "" {
        step_failed(problem)
        return
    }
    if cl.first_field(text) == "send" {
        feed, _ := cl.piped(&chain, step)
        if problem = builtin_send(text, feed); problem != "" {
            step_failed(problem)
            return
        }
        cl.done(&chain, true)
        return
    }
    if problem = manager_send(fmt.tprintf(":%s", text)); problem != "" {
        step_failed(problem)
        return
    }
    chain.waiting = true
}

// `:send <address> <line>`: the line, and the feed piped in, into that app's inbox.
@(private = "file")
builtin_send :: proc(text, feed: string) -> (problem: string) {
    rest := strings.trim_left_space(text[len("send"):])
    raw, address := cl.first_arg(rest)
    line := cl.arg_whole(strings.trim_space(rest[len(raw):]))
    if line == "" {
        return "usage: :send <address> <line>"
    }
    shared := fields_attach(address)
    if shared == nil {
        return fmt.tprintf("%s takes no lines", address)
    }
    defer fields.fields_detach(shared)
    line_text := strings.clone_to_cstring(line, context.temp_allocator)
    switch fields.inbox_put(shared, line_text, raw_data(feed), u32(len(feed))) {
    case fields.INBOX_BUSY:
        return fmt.tprintf("%s is busy with a line", address)
    case fields.INBOX_TOO_BIG:
        return fmt.tprintf("too big for %s's inbox", address)
    }
    return ""
}
