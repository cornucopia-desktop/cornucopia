// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config, built into the binary, into the config folder.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"
import "helix"

// A config already there is the user's and stays.
install :: proc(pearuser: ^Pearuser) -> int {
    if !ui.install_binary("pearuser") || !ui.install_file("pearuser", desktop_entry_path(), DESKTOP_ENTRY) {
        return 1
    }
    ui.config_write(pearuser, ui.path_expand(fmt.tprintf("~/.config/%s", pearuser.config_path)))
    fmt.println("installed. Run it as: sc2 pearuser")
    return 0
}

// Every file pearuser owns: the binary, its desktop entry, its config folder, its data folder. The
// grammars it built are in helix's runtime, which an installed helix shares: they go only when the
// user says so.
uninstall :: proc() -> int {
    paths := make([dynamic]string, context.temp_allocator)
    append(&paths, fmt.tprintf("%s/pearuser", ui.install_binaries()), desktop_entry_path(), ui.path_expand("~/.config/pearuser"), ui.path_expand("~/.local/share/pearuser"))
    if grammars := helix.grammars_folder(); os.exists(grammars) && confirmed(fmt.tprintf("remove the grammars in %s too? helix uses them as well [y/N] ", grammars)) {
        append(&paths, grammars)
    }
    return ui.uninstall_paths("pearuser", paths[:]) ? 0 : 1
}

// Launchers list it; figer hands an Exec starting with sc2 into its own window.
DESKTOP_ENTRY :: `[Desktop Entry]
Type=Application
Name=pearuser
Comment=Files, text and images
Exec=sc2 pearuser %F
Icon=system-file-manager
Terminal=false
Categories=Utility;FileManager;TextEditor;
`

@(private = "file")
desktop_entry_path :: proc() -> string {
    return ui.path_expand("~/.local/share/applications/pearuser.desktop")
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
