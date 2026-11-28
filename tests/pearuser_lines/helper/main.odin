// Runs lines in pearuser's Lua host, as a bind or the command line does, with no window: each
// runs until it ends, its runs off the frame taken as the frame takes them. Prints the status
// line after start, then after each line.
// Usage: helper <workspace> <line>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import pearuser "../../../pearuser/src"

main :: proc() {
    host: pearuser.Pearuser
    host.workspace = os.args[1]
    pearuser.lua_start(&host)
    fmt.println(strings.to_string(host.status))
    for line in os.args[2:] {
        pearuser.status_clear(&host)
        pearuser.line_start(&host, line)
        for len(host.waiting) > 0 {
            time.sleep(5 * time.Millisecond)
            pearuser.waiting_take(&host)
        }
        fmt.println(strings.to_string(host.status))
    }
}
