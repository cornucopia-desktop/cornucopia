// Searches fff's index of a folder as pearuser's picker does. Prints `path status` for each file
// found, or `path` for each folder.
// Usage: helper files <folder> <frecency folder> <query>
//        helper folders <folder> <frecency folder> <query>
//        helper moved <folder> <then folder> <frecency folder> <query>   files, after the index moves
//        helper fuzzy <query> <text>...   the texts that match, best first
package main

import "core:fmt"
import "core:os"
import "core:time"
import "../../../pearuser/src/fff"

main :: proc() {
    if os.args[1] == "fuzzy" {
        for index in fff.fuzzy(os.args[2], os.args[3:], 10) {
            fmt.println(os.args[3 + index])
        }
        return
    }
    moved := os.args[1] == "moved"
    frecency, query := os.args[len(os.args) - 2], os.args[len(os.args) - 1]
    finder, problem, ok := fff.open(os.args[2], frecency)
    if !ok {
        fmt.println("problem", problem)
        return
    }
    if moved {
        fff.files_search(finder, query, 10)
        if problem, ok = fff.move(finder, os.args[3]); !ok {
            fmt.println("problem", problem)
            return
        }
    }
    // The scan runs on fff's own threads.
    found: []fff.Found
    for _ in 0 ..< 50 {
        found = os.args[1] == "folders" ? fff.folders_search(finder, query, 10) : fff.files_search(finder, query, 10)
        if len(found) > 0 {
            break
        }
        time.sleep(100 * time.Millisecond)
    }
    for each in found {
        if os.args[1] == "folders" {
            fmt.println(each.path)
        } else {
            fmt.println(each.path, each.git_status)
        }
    }
    fff.close(finder)
}
