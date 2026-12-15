// Runs lines in pome's Lua host with no window, its first document open. Prints, after each line,
// its status line, a tab, and the shown document's path:line:column; then its file checked for a
// change on disk, and a tab, the lines a reload would ask about (- for none) and its first line.
// A line "edit" types x at the caret.
// Usage: helper <file> <line>...
package main

import "core:fmt"
import "core:os"
import "core:time"
import ui "libs:libsc2ui/src"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/helix"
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
        if line == "edit" {
            shown, _ := pome.area_text(&host)
            helix.insert(shown.document, "x")
        } else {
            pearhost.line_start(&host, line)
        }
        for len(pearhost.slots_used(&host.waiting)) > 0 {
            time.sleep(5 * time.Millisecond)
            pearhost.runs_take(&host)
        }
        shown, _ := pome.area_text(&host)
        caret := text.caret(shown)
        pearhost.text_disk_check(&host)
        asked := "-"
        if question, is_asked := host.reload_asked.?; is_asked {
            asked = fmt.tprint(question.differing)
        }
        fmt.printf("%s\t%s:%d:%d\t%s\t%s\n", pearhost.message_text(&host), ui.path_string(&shown.path), caret.line + 1, caret.column + 1, asked, helix.line(shown.document, 0))
    }
}
