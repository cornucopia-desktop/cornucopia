// Runs one of pearuser's file operations. Prints `ok` or `problem <text>`, then the placed paths.
// Usage: helper copy|move <folder> <path>..., helper trash <path>... or helper rename <path>
// <name>..., paths and names in pairs.
package main

import "core:fmt"
import "core:os"
import "../../../pearuser/src/operations"

main :: proc() {
    placed, problem: string
    ok: bool
    switch os.args[1] {
    case "copy":
        placed, problem, ok = operations.copy(os.args[3:], os.args[2])
    case "move":
        placed, problem, ok = operations.move(os.args[3:], os.args[2])
    case "trash":
        placed, problem, ok = operations.trash(os.args[2:])
    case "rename":
        paths, names: [dynamic]string
        for index := 2; index + 1 < len(os.args); index += 2 {
            append(&paths, os.args[index])
            append(&names, os.args[index + 1])
        }
        placed, problem, ok = operations.rename(paths[:], names[:])
    }
    fmt.println(ok ? "ok" : fmt.tprint("problem", problem))
    if placed != "" {
        fmt.println(placed)
    }
}
