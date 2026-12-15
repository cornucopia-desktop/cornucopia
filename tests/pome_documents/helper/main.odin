// Runs lines in pome's Lua host with no window, its first document open. Prints, after each line,
// its status line, a tab, and the shown document's path:line:column.
// Usage: helper <file> <line>...
package main

import "core:fmt"
import "core:os"
import "core:time"
import ui "libs:libsc2ui/src"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/text"

host: pome.Pome

main :: proc() {
    pearhost.language_servers_start(&host)
    pome.lua_start(&host)
    if problem, opened := pome.document_open(&host, os.args[1]); !opened {
        fmt.println(problem)
        os.exit(1)
    }
    for line in os.args[2:] {
        pearhost.message_clear(&host)
        pearhost.line_start(&host, line)
        for len(pearhost.slots_used(&host.waiting)) > 0 {
            time.sleep(5 * time.Millisecond)
            pearhost.runs_take(&host)
        }
        shown := pome.document_shown(&host)
        caret := text.caret(shown)
        fmt.printf("%s\t%s:%d:%d\n", pearhost.message_text(&host), ui.path_string(&shown.path), caret.line + 1, caret.column + 1)
    }
}
