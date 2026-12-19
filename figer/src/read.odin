// A home's read of its system: jobs whose output fills one arena while the page shows the other,
// swapped when the read's last job ends. A change is a job too, and its end starts a read.
package figer

import "base:runtime"
import "core:mem/virtual"
import "core:time"
import ui "libs:libsc2ui/src"

READ_SETTLE :: 200 * time.Millisecond  // a watched read's wait after a change, for the ones that come with it

Read :: struct($Part: typeid) {
    begin:   proc(),  // starts the read's jobs
    take:    proc(figer: ^Figer, part: Part, output: string, ran: bool),
    show:    proc(),  // puts what the read took on the page
    jobs:    [dynamic]Read_Job(Part),
    changes: [dynamic]^Job,
    again:   bool,  // a read was asked for while one ran
    watched: bool,  // the home watches its system, which reports figer's own changes too
    settle:  ui.Timer,
    armed:   bool,  // a read starts when settle is due
    arenas:  [2]virtual.Arena,
    filling: int,  // the arena the read fills
}

Read_Job :: struct($Part: typeid) {
    part: Part,
    job:  ^Job,
}

// Starts a read, or one after the read running.
read_start :: proc(read: ^Read($Part)) {
    read.armed = false
    if len(read.jobs) > 0 {
        read.again = true
        return
    }
    virtual.arena_free_all(&read.arenas[read.filling])
    read.begin()
}

// Starts a read for a change: one read for all that come within READ_SETTLE when it is watched.
read_follow :: proc(read: ^Read($Part)) {
    if !read.watched || (read.settle.events == nil && !ui.timer_open(&read.settle)) {
        read_start(read)
    } else if !read.armed {
        read.armed = true
        ui.timer_set(&read.settle, READ_SETTLE)
    }
}

read_job_start :: proc(read: ^Read($Part), part: Part, command: ..string) {
    append(&read.jobs, Read_Job(Part){part, job_start(..command)})
}

// A part that work reads itself, on the job's thread.
read_work_start :: proc(read: ^Read($Part), part: Part, work: proc(job: ^Job), arguments: ..string) {
    job := job_new(..arguments)
    job.work = work
    append(&read.jobs, Read_Job(Part){part, job})
    job_begin(job)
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
        read_follow(read)
    }
    if ui.timer_take(&read.settle) && read.armed {
        read_start(read)
    }
}
