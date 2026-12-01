// Commands as root through sudo, which reads the password on stdin, never on the command line,
// where ps shows it. The first root job asks `sudo -n true` whether sudo wants a password; if it
// does, jobs wait while it is asked over the area and checked with `sudo -v`, and figer then
// holds it until it ends.
package figer

import "core:mem"
import "core:sys/linux"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

Root_Stage :: enum {
    Unasked,
    Probing,
    Asking,
    Checking,
    Held,      // checked, and given to each job
    Unneeded,  // sudo asks none: NOPASSWD, or a login it still holds
}

Root :: struct {
    stage:    Root_Stage,
    password: ui.Secret,
    waiting:  [dynamic]^Job,  // for the password
    check:    ^Job,           // while Probing or Checking
}

root: Root

@(private = "file")
PR_SET_DUMPABLE :: 4

// The held password stays out of swap, core files and other processes' ptrace and /proc/PID/mem.
root_shield :: proc() {
    linux.prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)
    linux.mlock(&root.password.buffer, size_of(root.password.buffer))
}

// (hole root-password-held :tags (figer pre-release) :sev gap) the password is kept until figer ends and fed to each job; it should go to `sudo -v` once, be zeroed right after, and later jobs run `sudo -n`, asking again when that fails.
// A job of command under sudo. It starts once the password is held.
root_job_start :: proc(command: ..string) -> ^Job {
    full := make([dynamic]string, context.temp_allocator)
    append(&full, "sudo", "-S", "-p", "", "--")
    append(&full, ..command)
    job := job_new(..full[:])
    #partial switch root.stage {
    case .Held:
        root_begin(job)
        return job
    case .Unneeded:
        job_begin(job)
        return job
    case .Unasked:
        root.stage = .Probing
        root.check = job_start("sudo", "-n", "true")
    }
    append(&root.waiting, job)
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
    if ui.secret_field(figer, &root.password) {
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

// Takes the probe or the check when it ends; called each frame. A wrong password is asked again.
root_end :: proc(figer: ^Figer) {
    #partial switch root.stage {
    case .Probing:
        if !job_ended(root.check) {
            return
        }
        if _, ran := job_end_quietly(root.check); !ran {
            root.stage = .Asking
            return
        }
        root.stage = .Unneeded
        for job in root.waiting {
            job_begin(job)
        }
        clear(&root.waiting)
    case .Checking:
        if !job_ended(root.check) {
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
}

// Gives job the password and its newline; the job zeroes its own copy.
@(private = "file")
root_begin :: proc(job: ^Job) {
    input: [len(root.password.buffer) + 1]u8
    length := copy(input[:], ui.secret_text(&root.password))
    input[length] = '\n'
    job_begin_with_input(job, input[:length + 1])
    mem.zero_explicit(&input, len(input))
}

@(private = "file")
root_forget :: proc() {
    ui.secret_forget(&root.password)
}
