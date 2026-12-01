// `figer --install` and `--uninstall`: the binary and its kippsrv claim, as figer has no config
// of its own.
package figer

import "core:fmt"
import piece "libs:libpiece/src"

CLAIM :: #load("figer.lua", string)
CLAIM_PATH :: "~/.local/share/kippsrv/sources.d/figer.lua"

install :: proc() -> int {
    if !piece.install_binary("figer") || !piece.install_file("figer", CLAIM_PATH, CLAIM) {
        return 1
    }
    fmt.println("installed. Run it as: sc2 figer")
    return 0
}

uninstall :: proc() -> int {
    return piece.uninstall("figer", {"~/.local/bin/figer", CLAIM_PATH}) ? 0 : 1
}
