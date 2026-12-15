// Steps on pome's files with no window: "open PATH", "caret LINE" (its end, counted from 0),
// "column LINE" (its start), "at LINE COLUMN", "type TEXT",
// "erase N" (N chars back), "follow" (the listing read again if its folder changed), or a line to
// run. After each, a frame's filter check. Prints, after each step: the area's path, the caret's
// line, its text with | for line breaks, the status line, and the first line shown.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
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
    ui.watch_open(&host.watch)
    for step in os.args[1:] {
        pearhost.message_clear(&host)
        kind, _, argument := strings.partition(step, " ")
        shown, _ := pome.area_text(&host)
        switch kind {
        case "open":
            if problem, opened := pome.document_open(&host, argument); !opened {
                pearhost.say(&host, problem)
            }
        case "caret", "column":
            line, _ := strconv.parse_int(argument)
            text.go_to(shown, {line, kind == "caret" ? max(int) : 0})
        case "at":
            line_text, _, column_text := strings.partition(argument, " ")
            line, _ := strconv.parse_int(line_text)
            column, _ := strconv.parse_int(column_text)
            text.go_to(shown, {line, column})
        case "type":
            helix.insert(shown.document, argument)
        case "erase":
            count, _ := strconv.parse_int(argument)
            helix.delete(shown.document, .Character_Left, count)
        case "follow":
            time.sleep(200 * time.Millisecond)
            pome.listings_follow(&host)
        case:
            pearhost.line_start(&host, step)
        }
        pome.files_take(&host)
        shown, _ = pome.area_text(&host)
        contents, _ := strings.replace_all(text.contents(shown), "\n", "|")
        fmt.printf("%s\t%d\t%s\t%s\t%d\n", ui.path_string(&shown.path), text.caret(shown).line, contents, pearhost.message_text(&host), shown.top_line)
    }
}
