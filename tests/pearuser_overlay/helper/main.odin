// Edits the Lua overlay as a person does in its tab, with no window, and runs lines between.
// The first line is the status line after lua_edit, then "plain text" and nothing more when the
// user's file opened as plain text. Each step prints one line: the status line after it.
// Usage: helper <workspace> <step>...
//   edit <find> <replace>   the overlay's text with find replaced, then the save line ctrl+s runs
//   toggle <find>           toggle_op with the caret on the first line holding find
//   line <text>             runs a line
//   tabs                    prints the tab count and the shown tab's name in place of the status line
//   terminal                prints what lines gave the workspace terminal in place of the status line
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import pearuser "../../../pearuser/src"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/text"

main :: proc() {
    host: pearuser.Pearuser
    ui.path_set(&host.workspace, os.args[1])
    pearhost.language_servers_start(&host)
    pearuser.lua_start(&host)
    pearhost.line_start(&host, "lua_edit")
    fmt.println(pearhost.message_text(&host))
    overlay, is_overlay := &host.tabs[0].body.(pearuser.Lua_Overlay)
    if !is_overlay {
        fmt.println("plain text")
        return
    }
    for index := 2; index < len(os.args); {
        pearhost.message_clear(&host)
        switch os.args[index] {
        case "edit":
            contents := text.contents(&overlay.text)
            edited, _ := strings.replace(contents, os.args[index + 1], os.args[index + 2], 1, context.temp_allocator)
            text.contents_replace(&overlay.text, edited)
            pearhost.line_start(&host, "save")
            index += 3
        case "toggle":
            contents := text.contents(&overlay.text)
            line := strings.count(contents[:strings.index(contents, os.args[index + 1])], "\n")
            text.contents_replace(&overlay.text, contents)
            text.go_to_line(&overlay.text, line)
            pearhost.line_start(&host, "toggle_op")
            index += 2
        case "tabs":
            fmt.println(len(host.tabs), pearuser.tab_name(&host.tabs[host.shown.(pearuser.Tab_Index)]))
            index += 1
            continue
        case "terminal":
            fmt.println(strings.trim_space(strings.to_string(host.workspace_terminal_output)))
            index += 1
            continue
        case "line":
            pearhost.line_start(&host, os.args[index + 1])
            for len(pearhost.slots_used(&host.waiting)) + len(pearhost.slots_used(&host.file_runs)) > 0 {
                time.sleep(5 * time.Millisecond)
                pearhost.runs_take(&host)
                pearuser.file_runs_take(&host)
            }
            index += 2
        }
        fmt.println(pearhost.message_text(&host))
    }
}
