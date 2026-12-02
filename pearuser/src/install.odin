// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import piece "libs:libpiece/src"
import ui "libs:libsc2ui/src"
import "helix"
import "history"

// A config already there is the user's and stays.
install :: proc(pearuser: ^Pearuser) -> int {
    if !piece.install_binary("pearuser") || !piece.install_file("pearuser", DESKTOP_ENTRY_PATH, DESKTOP_ENTRY) {
        return 1
    }
    ui.config_write(pearuser, ui.path_expand(fmt.tprintf("~/.config/%s", pearuser.config_path)))
    fmt.println("installed. Run it as: sc2 pearuser")
    return 0
}

// Every file pearuser owns: the binary, its desktop entry, its config, data and state folders. The
// grammars it built are in helix's runtime, which an installed helix shares: they go only when the
// user says so.
uninstall :: proc() -> int {
    paths := make([dynamic]string, context.temp_allocator)
    append(&paths, "~/.local/bin/pearuser", DESKTOP_ENTRY_PATH, "~/.config/pearuser", "~/.local/share/pearuser")
    if history_path, found := history.path(); found {
        append(&paths, os.dir(history_path))
    }
    if grammars := helix.grammars_folder(); os.exists(grammars) && confirmed(fmt.tprintf("remove the grammars in %s too? helix uses them as well [y/N] ", grammars)) {
        append(&paths, grammars)
    }
    return piece.uninstall("pearuser", paths[:]) ? 0 : 1
}

// Launchers list it; figer hands an Exec starting with sc2 into its own window.
DESKTOP_ENTRY :: #load("pearuser.desktop", string)
DESKTOP_ENTRY_PATH :: "~/.local/share/applications/pearuser.desktop"

// A yes typed in answer to question.
@(private = "file")
confirmed :: proc(question: string) -> bool {
    fmt.print(question)
    answer: [64]u8
    count, _ := os.read(os.stdin, answer[:])
    reply := strings.to_lower(strings.trim_space(string(answer[:count])), context.temp_allocator)
    return reply == "y" || reply == "yes"
}
