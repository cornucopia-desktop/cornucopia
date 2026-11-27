// `pearuser --install` and `--uninstall`, shaped like kippsrv's: the binary into ~/.local/bin,
// the default config and the bash grammar, both built into the binary, into their folders.
package pearuser

import "core:fmt"

// (hole install :tags pearuser :sev gap) --install copies nothing and --uninstall removes nothing.
install :: proc() -> int {
    fmt.eprintln("pearuser: --install is not built yet.")
    return 1
}

// Every file pearuser owns: the binary, its config folder, its data folder with the grammars.
uninstall :: proc() -> int {
    fmt.eprintln("pearuser: --uninstall is not built yet.")
    return 1
}
