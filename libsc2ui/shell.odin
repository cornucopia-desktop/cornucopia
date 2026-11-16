package ui

import "core:strings"
import "core:sys/posix"

// Runs a shell command and waits for it; true when it exits 0.
shell_wait :: proc(command: string) -> bool {
    process := shell_start(strings.clone_to_cstring(command, context.temp_allocator))
    if process < 0 {
        return false
    }
    status: i32
    posix.waitpid(process, &status, {})
    return posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0
}

// Runs a shell command on its own: its parent exits at once, so it is never the app's child and
// never waited for.
shell_detach :: proc(command: string) {
    line := strings.clone_to_cstring(command, context.temp_allocator)
    parent := posix.fork()
    if parent == 0 {
        posix.setsid()
        shell_start(line)
        posix._exit(0)
    }
    if parent > 0 {
        posix.waitpid(parent, nil, {})
    }
}

// Between fork and exec, only calls that are safe in a child of a threaded program.
@(private = "file")
shell_start :: proc(line: cstring) -> posix.pid_t {
    process := posix.fork()
    if process == 0 {
        posix.execl("/bin/sh", "sh", "-c", line, nil)
        posix._exit(127)
    }
    return process
}
