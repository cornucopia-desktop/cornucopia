// `figer --install` and `--uninstall`: only the binary, as figer has no config of its own.
package figer

import "core:fmt"
import piece "libs:libpiece/src"

install :: proc() -> int {
    if !piece.install_binary("figer") {
        return 1
    }
    fmt.println("installed. Run it as: sc2 figer")
    return 0
}

uninstall :: proc() -> int {
    return piece.uninstall("figer", {"~/.local/bin/figer"}) ? 0 : 1
}
