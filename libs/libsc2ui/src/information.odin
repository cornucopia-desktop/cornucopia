package ui

import "core:fmt"
import "core:os"

// `<app> --version`, `--license` and `--readme` print and exit; any other arguments return to the app.
information_flags :: proc(name: string, version: int, notices, readme: string) {
    if len(os.args) != 2 {
        return
    }
    switch os.args[1] {
    case "--version":
        fmt.printfln("%s %02d", name, version)
    case "--license":
        fmt.print(notices)
    case "--readme":
        fmt.print(readme)
    case:
        return
    }
    os.exit(0)
}
