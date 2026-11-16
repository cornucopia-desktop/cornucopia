package main

import "core:fmt"
import "../vendor/cl"

// `:send` is plumer's; every other `:x` goes to oranger, which reports the ones it lacks.
builtin_run :: proc(step: cl.Step) {
    if cl.first_field(step.text) == "send" {
        ok, message := builtin_send(step.text)
        if !ok {
            step_failed(message)
            return
        }
        cl.done(&chain, true)
        return
    }
    if problem := manager_send(fmt.tprintf(":%s", step.text)); problem != "" {
        step_failed(problem)
        return
    }
    chain.waiting = true
}

// (hole plumer-send :tags (plumer fields) :sev gap) :send waits for libsc2fields (U).
builtin_send :: proc(text: string) -> (ok: bool, message: string) {
    return false, "fields unbuilt"
}
