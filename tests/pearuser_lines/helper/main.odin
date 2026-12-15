// Runs lines in pearuser's Lua host, as a bind or the command line does, with no window: each
// runs until it ends, its runs off the frame taken as the frame takes them. Prints the status
// line after start, then after each line its status line, a tab, and the output waiting for t0.
// The config is read before each line, as pearuser reads it again when it changes.
// Usage: helper <workspace> <line>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import forms "../../../vendor/forms/libforms/src"
import pearuser "../../../pearuser/src"
import pearhost "../../../pearuser/src/host"

main :: proc() {
    host: pearuser.Pearuser
    ui.path_set(&host.workspace, os.args[1])
    host.config_path = "pearuser/pearuser.conf"
    pearhost.language_servers_start(&host)
    pearuser.lua_start(&host)
    fmt.println(pearhost.message_text(&host))
    for line in os.args[2:] {
        config := fmt.ctprintf("%s/pearuser/pearuser.conf", os.get_env("XDG_CONFIG_HOME", context.temp_allocator))
        file := forms.read(config)
        pearuser.config_read(&host, file)
        forms.close(file)
        pearhost.message_clear(&host)
        strings.builder_reset(&host.workspace_terminal_output)
        pearhost.line_start(&host, line)
        for len(pearhost.slots_used(&host.waiting)) + len(pearhost.slots_used(&host.file_runs)) > 0 {
            time.sleep(5 * time.Millisecond)
            pearhost.runs_take(&host)
            pearuser.file_runs_take(&host)
        }
        fmt.printf("%s\t%s\n", pearhost.message_text(&host), strings.trim_right(strings.to_string(host.workspace_terminal_output), "\n"))
    }
}
