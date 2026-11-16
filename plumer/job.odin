package main

import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "../vendor/cl"

// One `sh -c` child on the tty, in its own foreground process group.
Job :: struct {
    process: posix.pid_t,
    handle:  posix.FD, // pidfd, readable once the job exits; -1 when no job runs
    output:  posix.FD, // memfd for a step that feeds the next; -1 when stdout is the tty
}

job := Job {
    handle = -1,
    output = -1,
}

job_start :: proc(text, feed: string, fed, captured: bool) -> (problem: string) {
    input: posix.FD = -1
    if fed {
        input = memfd_holding(feed)
        if input < 0 {
            return "cannot hold the feed"
        }
    }
    if captured {
        job.output = memfd_holding("")
    }
    command := strings.clone_to_cstring(text, context.temp_allocator)
    line_hide()
    terminal_cooked()
    process := posix.fork()
    if process == 0 {
        job_child(command, input, job.output)
    }
    if input >= 0 {
        posix.close(input)
    }
    handle, error := linux.pidfd_open(linux.Pid(process), {})
    if process < 0 || error != .NONE {
        job_clear()
        return "cannot start sh"
    }
    // Both sides set the group, so neither races the other.
    posix.setpgid(process, process)
    posix.tcsetpgrp(posix.STDIN_FILENO, process)
    job.process = process
    job.handle = posix.FD(handle)
    return ""
}

job_finish :: proc() {
    status: i32
    posix.waitpid(job.process, &status, {})
    code := posix.WIFEXITED(status) ? int(posix.WEXITSTATUS(status)) : 128 + int(posix.WTERMSIG(status))
    interrupted := posix.WIFSIGNALED(status) && posix.WTERMSIG(status) == .SIGINT
    if interrupted {
        terminal_write("\n") // after the tty's own ^C
    } else if job.output >= 0 {
        cl.feed_set(&chain, memfd_text(job.output))
    } else {
        line_fresh()
    }
    job_clear()
    // ctrl+c ends the whole line, as in bash: an `||` after it does not run.
    if interrupted {
        cl.reset(&chain)
        pump()
        return
    }
    step_answered(code)
}

// The tty back to plumer, raw.
@(private = "file")
job_clear :: proc() {
    for descriptor in ([?]posix.FD{job.handle, job.output}) {
        if descriptor >= 0 {
            posix.close(descriptor)
        }
    }
    job = {
        handle = -1,
        output = -1,
    }
    posix.tcsetpgrp(posix.STDIN_FILENO, posix.getpgrp())
    terminal_raw()
}

@(private = "file")
job_child :: proc(command: cstring, input, output: posix.FD) -> ! {
    posix.setpgid(0, 0)
    posix.tcsetpgrp(posix.STDIN_FILENO, posix.getpid())
    // Ignored signals stay ignored across exec; SIGTSTP stays ignored, there is no job control.
    posix.signal(.SIGTTOU, auto_cast posix.SIG_DFL)
    posix.signal(.SIGPIPE, auto_cast posix.SIG_DFL)
    if input >= 0 {
        posix.dup2(input, posix.STDIN_FILENO)
    }
    if output >= 0 {
        posix.dup2(output, posix.STDOUT_FILENO)
    }
    arguments := [?]cstring{"sh", "-c", command, nil}
    posix.execv("/bin/sh", &arguments[0])
    posix._exit(127)
}

// A memfd never blocks either side, so a feed of any size cannot deadlock against its job.
@(private = "file")
memfd_holding :: proc(text: string) -> posix.FD {
    memory, error := linux.memfd_create("plumer-feed", {.CLOEXEC})
    if error != .NONE {
        return -1
    }
    rest := transmute([]u8)text
    for len(rest) > 0 {
        written, _ := linux.write(memory, rest)
        if written <= 0 {
            linux.close(memory)
            return -1
        }
        rest = rest[written:]
    }
    linux.lseek(memory, 0, .SET)
    return posix.FD(memory)
}

@(private = "file")
memfd_text :: proc(memory: posix.FD) -> string {
    text := strings.builder_make(context.temp_allocator)
    chunk: [65536]u8
    posix.lseek(memory, 0, .SET)
    for {
        count := posix.read(memory, &chunk[0], len(chunk))
        if count <= 0 {
            break
        }
        strings.write_bytes(&text, chunk[:count])
    }
    return strings.to_string(text)
}
