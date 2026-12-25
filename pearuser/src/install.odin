// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder, and the kippsrv source file
// that starts it for file dialogs.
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
    installed := piece.install_binary("pearuser") && piece.install_file("pearuser", DESKTOP_ENTRY_PATH, DESKTOP_ENTRY)
    installed &&= piece.install_file("pearuser", ICON_PATH, ICON)
    installed &&= piece.install_file("pearuser", DIALOG_SOURCE_PATH, DIALOG_SOURCE)
    if !installed {
        return 1
    }
    ui.config_write(pearuser, ui.path_expand(fmt.tprintf("~/.config/%s", pearuser.config_path)))
    fmt.println("installed. Run it as: sc2 pearuser")
    return 0
}

// Every file pearuser owns: the binary, its desktop entry and icon, its config, data and state folders. The
// grammars it built are in helix's runtime, which an installed helix shares: they go only when the
// user says so.
uninstall :: proc() -> int {
    paths := make([dynamic]string, context.temp_allocator)
    append(&paths, "~/.local/bin/pearuser", DESKTOP_ENTRY_PATH, ICON_PATH, DIALOG_SOURCE_PATH, "~/.config/pearuser", "~/.local/share/pearuser")
    if history_path, found := history.path("pearuser"); found {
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

ICON :: #load("../../assets/pear-logo.svg", string)
ICON_PATH :: "~/.local/share/icons/hicolor/scalable/apps/pearuser.svg"

// kippsrv runs it: each file dialog asked over kipp starts a pearuser to answer it.
DIALOG_SOURCE :: #load("filechooser-pearuser.lua", string)
DIALOG_SOURCE_PATH :: "~/.local/share/kippsrv/sources.d/filechooser-pearuser.lua"

// A yes typed in answer to question.
@(private = "file")
confirmed :: proc(question: string) -> bool {
    fmt.print(question)
    answer: [64]u8
    count, _ := os.read(os.stdin, answer[:])
    reply := strings.to_lower(strings.trim_space(string(answer[:count])), context.temp_allocator)
    return reply == "y" || reply == "yes"
}
