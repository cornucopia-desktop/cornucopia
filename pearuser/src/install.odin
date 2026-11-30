// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"
import "helix"

// A config already there is the user's and stays.
// (hole install-shared :tags (pearuser standalone pre-release) :sev gap) publish, on_path and the remove loop are pearuser's own; figer's --install needs the same, so they belong in libsc2ui.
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
    ui.config_write(pearuser, ui.path_expand(fmt.tprintf("~/.config/%s", pearuser.config_path)))
    if !on_path(binaries) {
        fmt.printfln("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"", binaries, binaries)
    }
    // (hole install-desktop-entry :tags (pearuser pre-release) :sev gap) writes no ~/.local/share/applications/pearuser.desktop with Exec=sc2 pearuser %F, so neither figer (which hands an Exec starting with sc2 into its window) nor any other launcher lists it; --uninstall should remove it. Any other app that gains --install writes its own.
    fmt.println("installed. Run it as: sc2 pearuser")
    return 0
}

// Every file pearuser owns: the binary, its config folder, its data folder. The grammars it built
// are in helix's runtime, which an installed helix shares: they go only when the user says so.
uninstall :: proc() -> int {
    paths := make([dynamic]string, context.temp_allocator)
    append(&paths, fmt.tprintf("%s/pearuser", user_binaries()), ui.path_expand("~/.config/pearuser"), ui.path_expand("~/.local/share/pearuser"))
    if grammars := helix.grammars_folder(); os.exists(grammars) && confirmed(fmt.tprintf("remove the grammars in %s too? helix uses them as well [y/N] ", grammars)) {
        append(&paths, grammars)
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

// A yes typed in answer to question.
@(private = "file")
confirmed :: proc(question: string) -> bool {
    fmt.print(question)
    answer: [64]u8
    count, _ := os.read(os.stdin, answer[:])
    reply := strings.to_lower(strings.trim_space(string(answer[:count])), context.temp_allocator)
    return reply == "y" || reply == "yes"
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
