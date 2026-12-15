// Prints, for each text, the ghosts pome's command line offers for its last word, one a line
// after the text and a tab, in order.
// Usage: helper <file> <text>...
package main

import "core:fmt"
import "core:os"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"

host: pome.Pome

main :: proc() {
    pearhost.language_servers_start(&host)
    pome.lua_start(&host)
    pome.document_open(&host, os.args[1])
    for text in os.args[2:] {
        _, ghosts := pome.command_line_ghosts(&host, text)
        fmt.print(text)
        for ghost in ghosts {
            fmt.printf("\t%q", ghost)
        }
        fmt.println()
    }
}
