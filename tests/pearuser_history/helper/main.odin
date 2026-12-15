// `read PATH`: `ok` and the lines history keeps from the file, or `problem <text>`.
// `add LINE...`: the file's text after each line is added to no lines.
// `append PATH LINE...`: each line appended to the file.
// `path`: `found <path>` or `none`.
package main

import "core:fmt"
import "core:os"
import "../../../pearuser/src/history"

main :: proc() {
    switch os.args[1] {
    case "read":
        lines, problem := history.read(os.args[2])
        if problem != nil {
            fmt.println("problem", os.error_string(problem))
            return
        }
        fmt.println("ok")
        for line in lines {
            fmt.println(line)
        }
    case "add":
        lines := make([dynamic]string)
        for line in os.args[2:] {
            history.add(&lines, line)
        }
        fmt.print(history.text(lines[:]))
    case "append":
        for line in os.args[3:] {
            history.append_line(os.args[2], line)
        }
    case "path":
        if path, found := history.path("pearuser"); found {
            fmt.println("found", path)
        } else {
            fmt.println("none")
        }
    }
}
