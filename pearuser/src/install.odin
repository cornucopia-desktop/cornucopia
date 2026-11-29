// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import ui "figlibs:libsc2ui/src"

// A config already there is the user's and stays.
install :: proc(pearuser: ^Pearuser) -> int {
    if os.get_env("HOME", context.temp_allocator) == "" {
        fmt.eprintln("pearuser: no $HOME, so there is nowhere to install to.")
        return 1
    }
    executable := os.read_link("/proc/self/exe", context.temp_allocator) or_else os.args[0]
    binaries := user_binaries()
    if problem := os.make_directory_all(binaries); problem != nil && !os.is_dir(binaries) {
        fmt.eprintfln("pearuser: cannot create %s (%v).", binaries, problem)
        return 1
    }
    target := fmt.tprintf("%s/pearuser", binaries)
    if executable != target {
        if problem := publish(target, executable); problem != nil {
            fmt.eprintfln("pearuser: cannot write %s (%v).", target, problem)
            return 1
        }
    }
    fmt.printfln("  %s", target)
    ui.config_write(pearuser, fmt.tprintf("%s/%s", ui.config_home(), pearuser.config_path))
    if !on_path(binaries) {
        fmt.printfln("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"", binaries, binaries)
    }
    fmt.println("installed. Run it as: sc2host pearuser")
    return 0
}

// Every file pearuser owns: the binary, its config folder, its data folder with the grammars.
// (hole grammars-on-helix) grammars are pearuser's own, removed without a question; in helix's shared runtime, uninstall asks first.
uninstall :: proc() -> int {
    paths := []string{
        fmt.tprintf("%s/pearuser", user_binaries()),
        fmt.tprintf("%s/pearuser", ui.config_home()),
        fmt.tprintf("%s/pearuser", ui.data_home()),
    }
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
        return 1
    case removed == 0:
        fmt.println("nothing of pearuser is here to remove.")
    case:
        fmt.println("uninstalled.")
    }
    return 0
}

@(private = "file")
user_binaries :: proc() -> string {
    return fmt.tprintf("%s/.local/bin", os.get_env("HOME", context.temp_allocator))
}

// Staged beside the target and renamed over it, so a running copy keeps its old file.
@(private = "file")
publish :: proc(target, source: string) -> os.Error {
    stage := fmt.tprintf("%s.tmp", target)
    _ = os.remove(stage)
    os.copy_file(stage, source) or_return
    if problem := os.rename(stage, target); problem != nil {
        _ = os.remove(stage)
        return problem
    }
    return nil
}

@(private = "file")
on_path :: proc(folder: string) -> bool {
    rest := os.get_env("PATH", context.temp_allocator)
    for entry in strings.split_iterator(&rest, ":") {
        if entry == folder {
            return true
        }
    }
    return false
}
