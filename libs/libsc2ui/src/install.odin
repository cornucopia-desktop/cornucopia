// `<app> --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin, each
// path printed as it is written or removed.
package ui

import "core:fmt"
import "core:os"
import "core:strings"

// The running binary into ~/.local/bin/<name>.
install_binary :: proc(name: string) -> bool {
    if os.get_env("HOME", context.temp_allocator) == "" {
        fmt.eprintfln("%s: no $HOME, so there is nowhere to install to.", name)
        return false
    }
    executable := os.read_link("/proc/self/exe", context.temp_allocator) or_else os.args[0]
    binaries := install_binaries()
    if problem := os.make_directory_all(binaries); problem != nil && !os.is_dir(binaries) {
        fmt.eprintfln("%s: cannot create %s (%v).", name, binaries, problem)
        return false
    }
    target := fmt.tprintf("%s/%s", binaries, name)
    if executable != target {
        if problem := install_publish(target, executable); problem != nil {
            fmt.eprintfln("%s: cannot write %s (%v).", name, target, problem)
            return false
        }
    }
    fmt.printfln("  %s", target)
    if !install_on_path(binaries) {
        fmt.printfln("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"", binaries, binaries)
    }
    return true
}

// A file the install owns, such as a desktop entry, written anew each install.
install_file :: proc(name, path, text: string) -> bool {
    os.make_directory_all(os.dir(path))
    if problem := file_replace_with_string(path, text); problem != nil {
        fmt.eprintfln("%s: cannot write %s (%v).", name, path, problem)
        return false
    }
    fmt.printfln("  %s", path)
    return true
}

// Each of paths that is there, folders whole. False when one could not go.
uninstall_paths :: proc(name: string, paths: []string) -> bool {
    removed, failed := 0, 0
    for path in paths {
        if !os.exists(path) {
            continue
        }
        if problem := os.remove_all(path); problem != nil {
            fmt.eprintfln("  cannot remove %s (%v)", path, problem)
            failed += 1
            continue
        }
        fmt.printfln("  removed %s", path)
        removed += 1
    }
    switch {
    case failed > 0:
        fmt.eprintln("uninstall left files it had no rights to remove.")
        return false
    case removed == 0:
        fmt.printfln("nothing of %s is here to remove.", name)
    case:
        fmt.println("uninstalled.")
    }
    return true
}

install_binaries :: proc() -> string {
    return fmt.tprintf("%s/.local/bin", os.get_env("HOME", context.temp_allocator))
}

// Staged beside the target and renamed over it, so a running copy keeps its old file and a link
// at target is replaced, not followed.
@(private = "file")
install_publish :: proc(target, source: string) -> os.Error {
    bytes := os.read_entire_file(source, context.temp_allocator) or_return
    staged := os.create_temp_file(os.dir(target), fmt.tprintf(".%s.*", os.base(target))) or_return
    staged_path := strings.clone(os.name(staged), context.temp_allocator)
    problem := install_fill(staged, bytes)
    if closed := os.close(staged); problem == nil {
        problem = closed
    }
    if problem == nil {
        problem = os.rename(staged_path, target)
    }
    if problem != nil {
        os.remove(staged_path)
    }
    return problem
}

@(private = "file")
install_fill :: proc(staged: ^os.File, bytes: []u8) -> os.Error {
    os.write(staged, bytes) or_return
    os.fchmod(staged, os.perm_number(0o755)) or_return
    return os.sync(staged)
}

@(private = "file")
install_on_path :: proc(folder: string) -> bool {
    rest := os.get_env("PATH", context.temp_allocator)
    for entry in strings.split_iterator(&rest, ":") {
        if entry == folder {
            return true
        }
    }
    return false
}
