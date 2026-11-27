// Runs one of pearuser's file operations. Prints `ok` or `problem <text>`, then the placed paths.
// Usage: helper copy|move <folder> <path>... or helper trash <path>...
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
    }
    fmt.println(ok ? "ok" : fmt.tprint("problem", problem))
    if placed != "" {
        fmt.println(placed)
    }
}
