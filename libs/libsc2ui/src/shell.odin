package ui

import "core:strings"
import "core:sys/posix"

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

// Starts a program with its arguments, no shell between, on its own, as shell_detach does.
program_detach :: proc(arguments: []string) {
    argv := argv_make(arguments)
    parent := posix.fork()
    if parent == 0 {
        posix.setsid()
        program_fork(argv)
        posix._exit(0)
    }
    if parent > 0 {
        posix.waitpid(parent, nil, {})
    }
}

@(private = "file")
argv_make :: proc(arguments: []string) -> []cstring {
    argv := make([]cstring, len(arguments) + 1, context.temp_allocator)
    for argument, index in arguments {
        argv[index] = strings.clone_to_cstring(argument, context.temp_allocator)
    }
    return argv
}

// Between fork and exec, only calls that are safe in a child of a threaded program.
@(private = "file")
program_fork :: proc(argv: []cstring) -> posix.pid_t {
    process := posix.fork()
    if process == 0 {
        posix.execvp(argv[0], raw_data(argv))
        posix._exit(127)
    }
    return process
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
