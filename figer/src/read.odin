// A home's read of its system: jobs whose output fills one arena while the page shows the other,
// swapped when the read's last job ends. A change is a job too, and its end starts a read.
package figer

import "base:runtime"
import "core:mem/virtual"

Read :: struct($Part: typeid) {
    begin:   proc(),  // starts the read's jobs
    take:    proc(figer: ^Figer, part: Part, output: string, ran: bool),
    show:    proc(),  // puts what the read took on the page
    jobs:    [dynamic]Read_Job(Part),
    changes: [dynamic]^Job,
    again:   bool,  // a read was asked for while one ran
    arenas:  [2]virtual.Arena,
    filling: int,  // the arena the read fills
}

Read_Job :: struct($Part: typeid) {
    part: Part,
    job:  ^Job,
}

// Starts a read, or one after the read running.
read_start :: proc(read: ^Read($Part)) {
    if len(read.jobs) > 0 {
        read.again = true
        return
    }
    virtual.arena_free_all(&read.arenas[read.filling])
    read.begin()
}

read_job_start :: proc(read: ^Read($Part), part: Part, command: ..string) {
    append(&read.jobs, Read_Job(Part){part, job_start(..command)})
}

read_change_start :: proc(read: ^Read($Part), command: ..string) {
    append(&read.changes, job_start(..command))
}

read_job_start_as_root :: proc(read: ^Read($Part), part: Part, command: ..string) {
    append(&read.jobs, Read_Job(Part){part, root_job_start(..command)})
}

read_change_start_as_root :: proc(read: ^Read($Part), command: ..string) {
    append(&read.changes, root_job_start(..command))
}

// What the read takes lives here until the read after next.
read_allocator :: proc(read: ^Read($Part)) -> runtime.Allocator {
    return virtual.arena_allocator(&read.arenas[read.filling])
}

// Takes each ended job; called each frame.
read_end :: proc(figer: ^Figer, read: ^Read($Part)) {
    reading := len(read.jobs) > 0
    for index := len(read.jobs) - 1; index >= 0; index -= 1 {
        entry := read.jobs[index]
        if !job_ended(entry.job) {
            continue
        }
        ordered_remove(&read.jobs, index)
        output, ran := job_end(figer, entry.job)
        read.take(figer, entry.part, string(output), ran)
    }
    changed := false
    for index := len(read.changes) - 1; index >= 0; index -= 1 {
        if job_ended(read.changes[index]) {
            job_end(figer, read.changes[index])
            ordered_remove(&read.changes, index)
            changed = true
        }
    }
    if reading && len(read.jobs) == 0 {
        read.show()
        read.filling = 1 - read.filling
        changed |= read.again
        read.again = false
    }
    if changed {
        read_start(read)
    }
}
