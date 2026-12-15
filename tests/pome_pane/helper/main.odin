// Runs steps in pome's Lua host with no window, its first document open. A step is "enter LINE"
// (typed in the command line), "bind LINE" (run as a bind runs it) or "typing" (the command line
// opened). Prints, after each step: the runs held, the shown one's number, its line, and its
// output with each line break as |.
// Usage: helper <file> <step>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import forms "../../../vendor/forms/libforms/src"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"

host: pome.Pome

main :: proc() {
    pome.config_read(&host, forms.read_text("no user file", ""))  // the built-in settings
    pearhost.language_servers_start(&host)
    pome.lua_start(&host)
    if problem, opened := pome.document_open(&host, os.args[1]); !opened {
        fmt.println(problem)
        os.exit(1)
    }
    for step in os.args[2:] {
        pearhost.message_clear(&host)
        kind, _, line := strings.partition(step, " ")
        switch kind {
        case "enter": pome.pane_line_start(&host, line)
        case "bind": pearhost.line_start(&host, line)
        case "typing": host.command_line.typing = true
        case "result":
            target, _, ok := pome.pane_next(&host, line == "next" ? 1 : -1)
            fmt.println(ok ? target : "none")
            continue
        }
        for len(pearhost.slots_used(&host.waiting)) > 0 {
            time.sleep(5 * time.Millisecond)
            pearhost.runs_take(&host)
        }
        pane := &host.pane
        if pane.count == 0 {
            fmt.println("0")
            continue
        }
        run := &pane.runs[pane.shown]
        output, _ := strings.replace_all(strings.trim_right_space(strings.to_string(run.output)), "\n", "|")
        fmt.printf("%d\t%d\t%s\t%s\n", pane.count, pane.shown + 1, run.line, output)
    }
}
