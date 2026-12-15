// `plan OLD... -- TYPED...`: listing_plan's renames (a>b), trashes (-a) and makes (+a), or its
// problem. Else steps on pome's documents with no window: "open PATH", "set TEXT" (the shown
// document's text, | for each line break, as an edit), "caret LINE", "follow" (the listings read
// again if their folders changed), or a line to run. Prints, after each step, the shown
// document's path, whether it is modified, its text with | for line breaks, and the status line.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/text"

host: pome.Pome

main :: proc() {
    if os.args[1] == "plan" {
        split, _ := slice.linear_search(os.args, "--")
        plan, problem := pome.listing_plan(os.args[2:split], os.args[split + 1:])
        if problem != "" {
            fmt.println(problem)
            return
        }
        for rename in plan.renames {
            fmt.printf("%s>%s ", rename[0], rename[1])
        }
        for name in plan.trashes {
            fmt.printf("-%s ", name)
        }
        for name in plan.makes {
            fmt.printf("+%s ", name)
        }
        fmt.println()
        return
    }
    pearhost.language_servers_start(&host)
    pome.lua_start(&host)
    ui.watch_open(&host.watch)
    for step in os.args[1:] {
        pearhost.message_clear(&host)
        kind, _, argument := strings.partition(step, " ")
        switch kind {
        case "open":
            if problem, opened := pome.document_open(&host, argument); !opened {
                pearhost.say(&host, problem)
            }
        case "set":
            contents, _ := strings.replace_all(argument, "|", "\n")
            shown, _ := pome.area_text(&host)
            text.replace_diffed(shown, contents)
        case "caret":
            line, _ := strconv.parse_int(argument)
            shown, _ := pome.area_text(&host)
            text.go_to(shown, {line - 1, 0})
        case "follow":
            time.sleep(200 * time.Millisecond)
            pome.listings_follow(&host)
        case:
            pearhost.line_start(&host, step)
        }
        shown, has_text := pome.area_text(&host)
        if !has_text {
            fmt.printf("\t\t\t%s\n", pearhost.message_text(&host))
            continue
        }
        contents, _ := strings.replace_all(text.contents(shown), "\n", "|")
        fmt.printf("%s\t%v\t%s\t%s\n", ui.path_string(&shown.path), text.modified(shown), contents, pearhost.message_text(&host))
    }
}
