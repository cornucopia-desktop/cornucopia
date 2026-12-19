// Copy, move, rename and trash, as oter's fsop does them: cp and mv, never overwriting. These
// block; the line runs them off the frame.
package operations

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import ui "libs:libsc2ui/src"

BATCH_BYTES :: 128 * 1024  // of paths one cp or mv is given: the least Linux ever lets a command hold

// Each path into folder under its own name. A name already there stops it before anything is
// done; a later problem does not stop the rest of its batch. The new paths that are there, one a line.
copy :: proc(paths: []string, folder: string) -> (placed, problem: string, ok: bool) {
    return send(paths, folder, {"cp", "-a", "--update=none"})
}

move :: proc(paths: []string, folder: string) -> (placed, problem: string, ok: bool) {
    return send(paths, folder, {"mv", "--update=none"})
}

// Each path takes the name beside it, in its own folder. A name that is empty, . or .., or has a
// / in it, a name already there, or two paths given one name, stops it before anything is renamed.
// Where each is now, one a line.
rename :: proc(paths, names: []string) -> (placed, problem: string, ok: bool) {
    if len(paths) != len(names) {
        return "", fmt.tprintf("%d paths, but %d names", len(paths), len(names)), false
    }
    context.allocator = context.temp_allocator
    targets := make([dynamic]string)
    taken := make(map[string]struct {})
    for path, index in paths {
        name := names[index]
        if name == "" || name == "." || name == ".." || strings.contains_any(name, "/\x00") {
            return "", fmt.tprintf("%q cannot be a name", name), false
        }
        target := filepath.join({filepath.dir(path), name}, context.temp_allocator) or_else ""
        if present(target) {
            return "", fmt.tprintf("%s is there already", target), false
        }
        if target in taken {
            return "", fmt.tprintf("two of the paths are given the name %s", name), false
        }
        taken[target] = {}
        append(&targets, target)
    }
    for path, index in paths {
        from := strings.clone_to_cstring(path, context.temp_allocator)
        to := strings.clone_to_cstring(targets[index], context.temp_allocator)
        if problem := linux.renameat2(linux.AT_FDCWD, from, linux.AT_FDCWD, to, {.NOREPLACE}); problem != .NONE {
            return strings.join(targets[:index], "\n", context.temp_allocator), fmt.tprintf("cannot rename %s: %s", path, os.error_string(problem)), false
        }
    }
    return strings.join(targets[:], "\n", context.temp_allocator), "", true
}

// Whether anything is at path, a link to nothing included.
@(private = "file")
present :: proc(path: string) -> bool {
    status: linux.Stat
    return linux.lstat(strings.clone_to_cstring(path, context.temp_allocator), &status) == .NONE
}

// Into the home trash as the freedesktop spec has it: the file under Trash/files, a .trashinfo
// with its old path and the time under Trash/info. Where each went, one a line.
trash :: proc(paths: []string) -> (placed, problem: string, ok: bool) {
    files, info := ui.path_expand("~/.local/share/Trash/files"), ui.path_expand("~/.local/share/Trash/info")
    for folder in ([]string{files, info}) {
        if problem := os.make_directory_all(folder); problem != nil && problem != .Exist {
            return "", fmt.tprintf("cannot make %s: %s", folder, os.error_string(problem)), false
        }
    }
    placed_paths := make([dynamic]string, context.temp_allocator)
    for path in paths {
        name, reserved := info_reserve(info, path)
        if !reserved {
            return strings.join(placed_paths[:], "\n", context.temp_allocator), fmt.tprintf("cannot write a .trashinfo for %s", path), false
        }
        target := fmt.tprintf("%s/%s", files, name)
        if os.rename(path, target) == nil {
            append(&placed_paths, target)
            continue
        }
        if errors, moved := program_run({"mv", "-T", "--", path, target}); !moved {  // the trash is on another file system
            os.remove(fmt.tprintf("%s/%s.trashinfo", info, name))
            return strings.join(placed_paths[:], "\n", context.temp_allocator), errors, false
        }
        append(&placed_paths, target)
    }
    return strings.join(placed_paths[:], "\n", context.temp_allocator), "", true
}

@(private = "file")
send :: proc(paths: []string, folder: string, program: []string) -> (placed, problem: string, ok: bool) {
    targets := make([dynamic]string, context.temp_allocator)
    taken := make(map[string]struct {}, context.temp_allocator)
    for path in paths {
        target := fmt.tprintf("%s/%s", strings.trim_right(folder, "/"), filepath.base(path))
        if os.exists(target) {
            return "", fmt.tprintf("%s is there already", target), false
        }
        if target in taken {
            return "", fmt.tprintf("two of the paths are called %s", filepath.base(path)), false
        }
        if folder == path || strings.has_prefix(folder, strings.concatenate({path, "/"}, context.temp_allocator)) {
            return "", fmt.tprintf("%s cannot go inside itself", path), false
        }
        taken[target] = {}
        append(&targets, target)
    }
    for first := 0; first < len(paths); {
        command := make([dynamic]string, context.temp_allocator)
        append(&command, ..program)
        append(&command, "-t", folder, "--")
        end := first
        for bytes := 0; end < len(paths) && (end == first || bytes + len(paths[end]) <= BATCH_BYTES); end += 1 {
            append(&command, paths[end])
            bytes += len(paths[end])
        }
        if errors, ran := program_run(command[:]); !ran {
            there := slice.filter(targets[:end], present, context.temp_allocator)
            return strings.join(there, "\n", context.temp_allocator), errors, false
        }
        first = end
    }
    return strings.join(targets[:], "\n", context.temp_allocator), "", true
}

// NAME.trashinfo made new under info, its name taken by the file: the spec's way of claiming a
// name no other trasher takes. Its NAME, with a number added when the plain one is taken.
@(private = "file")
info_reserve :: proc(info, path: string) -> (name: string, ok: bool) {
    base := filepath.base(path)
    absolute, _ := filepath.abs(path, context.temp_allocator)
    now := libc.time(nil)
    stamp: [32]u8
    length := libc.strftime(raw_data(stamp[:]), len(stamp), "%Y-%m-%dT%H:%M:%S", libc.localtime(&now))
    contents := fmt.tprintf("[Trash Info]\nPath=%s\nDeletionDate=%s\n", path_escape(absolute), string(stamp[:length]))
    for number in 1 ..= 1000 {
        name = number == 1 ? base : fmt.tprintf("%s.%d", base, number)
        file, problem := os.open(fmt.tprintf("%s/%s.trashinfo", info, name), {.Write, .Create, .Excl})
        if problem == .Exist {
            continue
        }
        if problem != nil {
            return
        }
        _, written := os.write_string(file, contents)
        os.close(file)
        if written != nil {
            os.remove(fmt.tprintf("%s/%s.trashinfo", info, name))
            return
        }
        return name, true
    }
    return
}

// The spec's Path: percent-escaped, / kept.
@(private = "file")
path_escape :: proc(path: string) -> string {
    escaped := strings.builder_make(context.temp_allocator)
    for character in transmute([]u8)path {
        switch character {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '/', '-', '_', '.', '~':
            strings.write_byte(&escaped, character)
        case:
            fmt.sbprintf(&escaped, "%%%02X", character)
        }
    }
    return strings.to_string(escaped)
}

// Its stderr when it fails. Temp-allocated.
@(private = "file")
program_run :: proc(command: []string) -> (errors: string, ok: bool) {
    errors_read, errors_write, pipe_problem := os.pipe()
    if pipe_problem != nil {
        return fmt.tprintf("%s does not start: %s", command[0], os.error_string(pipe_problem)), false
    }
    defer os.close(errors_read)
    process, problem := os.process_start({command = command, stderr = errors_write})
    os.close(errors_write)
    if problem != nil {
        return fmt.tprintf("%s does not start: %s", command[0], os.error_string(problem)), false
    }
    bytes, _ := os.read_entire_file_from_file(errors_read, context.temp_allocator)
    state, _ := os.process_wait(process)
    if state.exit_code != 0 {
        return strings.trim_space(string(bytes)), false
    }
    return "", true
}
