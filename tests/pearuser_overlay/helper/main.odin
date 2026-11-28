// Edits the Lua overlay as a person does in its tab, with no window, and runs lines between.
// The first line is the status line after edit_lua, then "plain text" and nothing more when the
// user's file opened as plain text. Each step prints one line: the status line after it.
// Usage: helper <workspace> <step>...
//   edit <find> <replace>   the overlay's text with find replaced, saved as ctrl+s saves it
//   toggle <find>           toggle_op with the caret on the first line holding find
//   line <text>             runs a line
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import pearuser "../../../pearuser/src"
import "../../../pearuser/src/text"

main :: proc() {
    host: pearuser.Pearuser
    host.workspace = os.args[1]
    pearuser.lua_start(&host)
    pearuser.line_start(&host, "edit_lua")
    fmt.println(strings.to_string(host.status))
    overlay, is_overlay := &host.tabs[0].body.(pearuser.Lua_Overlay)
    if !is_overlay {
        fmt.println("plain text")
        return
    }
    for index := 2; index < len(os.args); {
        pearuser.status_clear(&host)
        switch os.args[index] {
        case "edit":
            contents := text.document_string(&overlay.text.document, context.temp_allocator)
            edited, _ := strings.replace(contents, os.args[index + 1], os.args[index + 2], 1, context.temp_allocator)
            text.contents_replace(&overlay.text, edited)
            pearuser.lua_overlay_save(&host, overlay)
            index += 3
        case "toggle":
            contents := text.document_string(&overlay.text.document, context.temp_allocator)
            line := strings.count(contents[:strings.index(contents, os.args[index + 1])], "\n")
            text.contents_replace(&overlay.text, contents)
            text.go_to_line(&overlay.text, line)
            pearuser.line_start(&host, "toggle_op")
            index += 2
        case "line":
            pearuser.line_start(&host, os.args[index + 1])
            for len(host.waiting) > 0 {
                time.sleep(5 * time.Millisecond)
                pearuser.waiting_take(&host)
            }
            index += 2
        }
        fmt.println(strings.to_string(host.status))
    }
}
