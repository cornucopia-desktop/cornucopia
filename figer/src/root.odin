// Commands as root through sudo, which reads the password on stdin, never on the command line,
// where ps shows it. A root job waits until the password is asked over the area and checked with
// `sudo -v`; figer then holds it until it ends.
package figer

import "core:mem"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

Root_Stage :: enum {
    Unasked,
    Asking,
    Checking,
    Held,  // checked, and given to each job
}

Root :: struct {
    stage:    Root_Stage,
    password: Text,
    waiting:  [dynamic]^Job,  // for the password
    check:    ^Job,           // while Checking
}

root: Root

// A job of command under sudo. It starts once the password is held.
root_job_start :: proc(command: ..string) -> ^Job {
    full := make([dynamic]string, context.temp_allocator)
    append(&full, "sudo", "-S", "-p", "", "--")
    append(&full, ..command)
    job := job_new(..full[:])
    if root.stage == .Held {
        root_begin(job)
        return job
    }
    append(&root.waiting, job)
    if root.stage == .Unasked {
        root.stage = .Asking
    }
    return job
}

// True while the area is the password's.
root_asking :: proc() -> bool {
    return root.stage == .Asking || root.stage == .Checking
}

// The password row; enter checks it, escape refuses every waiting job.
root_draw :: proc(figer: ^Figer) {
    ctx := figer.ctx
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, "sudo asks for your password")
    mu.layout_row(ctx, {ctx.text_width(nil, "Password "), -1}, 1)
    mu.label(ctx, "Password")
    if root.stage == .Checking {
        mu.label(ctx, "checking")
        return
    }
    buffer := root.password.buffer[:]
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&buffer[0])))
    if .SUBMIT in mu.textbox(ctx, buffer, &root.password.length, {.MASKED}) {
        ui.navigation_take(figer, .ENTER)
        root.stage = .Checking
        root.check = job_new("sudo", "-S", "-p", "", "-v")
        root_begin(root.check)
    } else if ui.navigation_presses(figer)[.ESCAPE] > 0 {
        ui.navigation_take(figer, .ESCAPE)
        root_forget()
        root.stage = .Unasked
        for job in root.waiting {
            job_refuse(job, "no password given")
        }
        clear(&root.waiting)
    }
}

// Takes the check when it ends; called each frame. A wrong password is asked again.
root_end :: proc(figer: ^Figer) {
    if root.stage != .Checking || !job_ended(root.check) {
        return
    }
    if _, ran := job_end(figer, root.check); !ran {
        root_forget()
        root.stage = .Asking
        return
    }
    root.stage = .Held
    for job in root.waiting {
        root_begin(job)
    }
    clear(&root.waiting)
}

// Gives job the password and its newline; the job zeroes its own copy.
@(private = "file")
root_begin :: proc(job: ^Job) {
    input: [len(root.password.buffer) + 1]u8
    length := copy(input[:], root.password.buffer[:root.password.length])
    input[length] = '\n'
    job_begin_with_input(job, input[:length + 1])
    mem.zero_explicit(&input, len(input))
}

@(private = "file")
root_forget :: proc() {
    mem.zero_explicit(&root.password.buffer, len(root.password.buffer))
    root.password.length = 0
}
