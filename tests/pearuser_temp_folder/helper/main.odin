// Makes pearuser's temp folder and prints `ok <path>` or `problem <text>`. Holds it until stdin
// closes, then removes it.
package main

import "core:fmt"
import "core:os"
import ui "libs:libsc2ui/src"
import "../../../pearuser/src/temp_folder"

main :: proc() {
    folder, problem := temp_folder.make()
    if problem != nil {
        fmt.println("problem", os.error_string(problem))
        return
    }
    fmt.println("ok", ui.path_string(&folder.path))
    os.flush(os.stdout)
    buffer: [64]u8
    for {
        read, _ := os.read(os.stdin, buffer[:])
        if read <= 0 {
            break
        }
    }
    temp_folder.remove(&folder)
}
