// Searches fff's index of a folder as pearuser's picker does. Prints `path status` for each file
// found, or `path` for each folder.
// Usage: helper files <folder> <frecency folder> <query>
//        helper folders <folder> <frecency folder> <query>
//        helper moved <folder> <then folder> <frecency folder> <query>   files, after the index moves
//        helper grep <folder> <frecency folder> <query>   `path:line: text [matched]` for each line
//                                                         found, page after page until fff finishes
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
    if os.args[1] == "grep" {
        grep_all(finder, query)
        fff.close(finder)
        return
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

grep_all :: proc(finder: fff.Finder, query: string) {
    for _ in 0 ..< 50 {
        if !fff.scanning(finder) {
            break
        }
        time.sleep(100 * time.Millisecond)
    }
    offset := 0
    for {
        found, next, finished := fff.grep(finder, query, offset, 20)
        for each in found {
            fmt.printf("%s:%d: %s [%s]\n", each.path, each.number, each.text, each.text[each.match_start:each.match_end])
        }
        if finished {
            return
        }
        offset = next
    }
}
