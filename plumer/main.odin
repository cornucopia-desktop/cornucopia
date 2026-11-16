package main

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:time"
import "../vendor/cl"

chain: cl.Chain

main :: proc() {
    if !terminal_open() {
        fmt.eprintln("plumer: stdin is not a terminal")
        os.exit(1)
    }
    lock_take()
    manager_connect()
    line_draw()
    for {
        loop_once()
    }
}

// One poll on the tty (not while a job owns it), oranger's socket and the job's pidfd.
@(private = "file")
loop_once :: proc() {
    watched := [3]posix.pollfd {
        {fd = job.handle >= 0 ? -1 : posix.STDIN_FILENO, events = {.IN}},
        {fd = manager.socket, events = {.IN}},
        {fd = job.handle, events = {.IN}},
    }
    timeout: i32 = manager.socket < 0 ? i32(time.duration_milliseconds(manager.backoff)) : -1
    posix.poll(&watched[0], len(watched), timeout)

    if watched[2].revents != {} {
        job_finish()
    }
    if watched[1].revents != {} {
        manager_input()
    }
    // An answer above may have started a job, which owns the tty from then on.
    if watched[0].revents != {} && job.handle < 0 {
        line_input()
    }
    if manager.socket < 0 && time.since(manager.attempted) >= manager.backoff {
        manager_connect()
    }
    free_all(context.temp_allocator)
}

// A typed line or a bind's line waits its turn behind the chain.
line_queue :: proc(text: string) {
    append(&chain.queue, text)
    pump()
}

// Runs steps until one has to wait on a job or an answer, or the queue is empty.
pump :: proc() {
    for !chain.waiting {
        step, ready := cl.next(&chain)
        if !ready {
            text := cl.dequeue(&chain) or_break
            line_say(fmt.tprintf("%s%s", PROMPT, text))
            cl.parse(&chain, text, rawptr(nil), no_alias)
            delete(text)
            continue
        }
        step_run(step)
    }
    line_draw()
}

@(private = "file")
step_run :: proc(step: cl.Step) {
    if !step.shell {
        builtin_run(step)
        return
    }
    text, problem := expand(step.text)
    if problem == "" {
        feed, fed := cl.piped(&chain, step)
        problem = job_start(text, feed, fed, step.feeds)
    }
    if problem != "" {
        step_failed(problem)
        return
    }
    chain.waiting = true
}

// A step that never went out.
step_failed :: proc(message: string) {
    if !cl.rescued(&chain) {
        line_say(fmt.tprintf("plumer: %s", message))
    }
    cl.done(&chain, false)
}

// A job's exit, or oranger's answer to a forwarded step.
step_answered :: proc(code: int, message := "") {
    if code != 0 && !cl.rescued(&chain) {
        if message != "" {
            line_say(message)
        }
        manager_show_drawer()
    }
    cl.job_done(&chain, code)
    pump()
}

// ctrl+c with no job: drops the chain waiting on oranger; its late answer is skipped by ref.
chain_drop :: proc() -> bool {
    if !chain.waiting {
        return false
    }
    cl.reset(&chain)
    delete(manager.reference)
    manager.reference = ""
    return true
}

@(private = "file")
no_alias :: proc(_: rawptr, _: string) -> string {
    return ""
}
