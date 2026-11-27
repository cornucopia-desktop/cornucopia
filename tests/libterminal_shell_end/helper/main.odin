// A shell that cds to a folder, then exits. Prints `ended` once it has, then the folder libterminal
// gives for it. Usage: helper <folder>
package main

import "core:fmt"
import "core:os"
import "core:strings"
import libterminal "../../../libterminal/src"

main :: proc() {
    handle := libterminal.open(80, 24, "/")
    send(handle, fmt.tprintf("cd '%s'\r", os.args[1]))
    folder := make([]u8, 4096)
    for libterminal.wait(handle) {
        libterminal.folder_read(handle, raw_data(folder), len(folder))
        if string(cstring(raw_data(folder))) == os.args[1] {
            break
        }
    }
    send(handle, "exit\r")
    for libterminal.wait(handle) {}
    if libterminal.ended(handle) {
        fmt.println("ended")
    }
    libterminal.folder_read(handle, raw_data(folder), len(folder))
    fmt.println(string(cstring(raw_data(folder))))
}

send :: proc(handle: ^libterminal.Handle, text: string) {
    libterminal.send_bytes(handle, raw_data(strings.clone(text)), len(text))
}
