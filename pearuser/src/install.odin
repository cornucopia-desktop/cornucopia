// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import ui "../../libsc2ui/src"

// A config already there is the user's and stays.
install :: proc(pearuser: ^Pearuser) -> int {
    if os.get_env("HOME", context.temp_allocator) == "" {
        fmt.eprintln("pearuser: no $HOME, so there is nowhere to install to.")
        return 1
    }
    executable := os.read_link("/proc/self/exe", context.temp_allocator) or_else os.args[0]
    bin := user_bin()
    if err := os.make_directory_all(bin); err != nil && !os.is_dir(bin) {
        fmt.eprintfln("pearuser: cannot create %s (%v).", bin, err)
        return 1
    }
    target := fmt.tprintf("%s/pearuser", bin)
    if executable != target {
        if err := publish(target, executable); err != nil {
            fmt.eprintfln("pearuser: cannot write %s (%v).", target, err)
            return 1
        }
    }
    fmt.printfln("  %s", target)
    ui.config_write(pearuser, fmt.tprintf("%s/%s", ui.config_home(), pearuser.config_path))
    if !on_path(bin) {
        fmt.printfln("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"", bin, bin)
    }
    fmt.println("installed. Run it as: sc2host pearuser")
    return 0
}

// Every file pearuser owns: the binary, its config folder, its data folder with the grammars.
uninstall :: proc() -> int {
    paths := []string{
        fmt.tprintf("%s/pearuser", user_bin()),
        fmt.tprintf("%s/pearuser", ui.config_home()),
        fmt.tprintf("%s/pearuser", data_home()),
    }
    removed, failed := 0, 0
    for path in paths {
        if !os.exists(path) {
            continue
        }
        if err := os.remove_all(path); err != nil {
            fmt.eprintfln("  cannot remove %s (%v)", path, err)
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

// $XDG_DATA_HOME, else ~/.local/share.
data_home :: proc() -> string {
    data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
    if data != "" {
        return data
    }
    return fmt.tprintf("%s/.local/share", os.get_env("HOME", context.temp_allocator))
}

@(private = "file")
user_bin :: proc() -> string {
    return fmt.tprintf("%s/.local/bin", os.get_env("HOME", context.temp_allocator))
}

// Staged beside the target and renamed over it, so a running copy keeps its old file.
@(private = "file")
publish :: proc(target, source: string) -> os.Error {
    stage := fmt.tprintf("%s.tmp", target)
    _ = os.remove(stage)
    os.copy_file(stage, source) or_return
    if err := os.rename(stage, target); err != nil {
        _ = os.remove(stage)
        return err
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
