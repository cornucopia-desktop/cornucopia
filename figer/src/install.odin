// `figer --install` and `--uninstall`: only the binary, as figer has no config of its own.
package figer

import "core:fmt"
import ui "libs:libsc2ui/src"

install :: proc() -> int {
    if !ui.install_binary("figer") {
        return 1
    }
    fmt.println("installed. Run it as: sc2 figer")
    return 0
}

uninstall :: proc() -> int {
    return ui.uninstall_paths("figer", {fmt.tprintf("%s/figer", ui.install_binaries())}) ? 0 : 1
}
