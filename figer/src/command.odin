// Running a system's commands and reading their output (ws.md decision 4). A failure is said in
// the CL.
package figer

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

// Runs command and gives its stdout.
command_run :: proc(figer: ^Figer, command: ..string) -> (output: []byte, ran: bool) {
    state, stdout, stderr, error := os.process_exec({command = command}, context.temp_allocator)
    if error != nil {
        say(figer, fmt.tprint(command[0], "did not start:", error))
        return
    }
    if !state.success {
        say(figer, strings.concatenate({command[0], ": ", strings.trim_space(string(stderr))}, context.temp_allocator))
        return
    }
    return stdout, true
}

// Runs command and reads its JSON into into.
command_read_json :: proc(figer: ^Figer, into: ^$T, allocator: runtime.Allocator, command: ..string) -> bool {
    output, ran := command_run(figer, ..command)
    if !ran {
        return false
    }
    if error := json.unmarshal(output, into, allocator = allocator); error != nil {
        say(figer, fmt.tprint(strings.join(command, " ", context.temp_allocator), "gave no JSON:", error))
        return false
    }
    return true
}

// The value of the first "key: value" line with key, indented or not, as `upower -i` and
// `bluetoothctl info` print them.
field_value :: proc(output, key: string) -> (value: string, found: bool) {
    text := output
    for line in strings.split_lines_iterator(&text) {
        name, colon, rest := strings.partition(strings.trim_left_space(line), ":")
        if colon != "" && name == key {
            return strings.trim_space(rest), true
        }
    }
    return
}
