// Cuts a file as pearuser's .conf view does. Prints each piece as `kind line problem`, then
// `whole` when the pieces' bytes give the file back, then `forms` or `foreign`. Usage: helper <path>.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import conf "../../../pearuser/src/conf"

main :: proc() {
    bytes, _ := os.read_entire_file(os.args[1], context.allocator)
    pieces := conf.cut(os.args[1], string(bytes))
    joined: strings.Builder
    for piece in pieces {
        strings.write_string(&joined, piece.bytes)
        if piece.kind != .Filler {
            fmt.println(piece.kind, piece.line, piece.problem)
        }
    }
    if strings.to_string(joined) == string(bytes) {
        fmt.println("whole")
    }
    fmt.println(conf.is_forms(pieces[:]) ? "forms" : "foreign")
}
