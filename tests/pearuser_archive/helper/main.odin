// Reads an archive as pearuser's listing does. Prints `ok` or `problem <kind>`, then for each place
// the listing shows: `at <folder>`, then its entries, `folder ` or `file ` before each.
// Usage: helper list <archive> [<path in it>]   its root, or there
//        helper back-forward <archive>          its root, back out of it, forward into it again
//        helper extract <archive> <path in it> <folder>
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "../../../pearuser/src/hz"
import "../../../pearuser/src/listing"

main :: proc() {
    switch os.args[1] {
    case "list", "back-forward":
        items, problem := hz.list(os.args[2])
        if problem != .None {
            fmt.println("problem", problem)
            return
        }
        fmt.println("ok")
        shown: listing.Listing
        listing.open(&shown, filepath.dir(os.args[2]))
        listing.archive_enter(&shown, os.args[2], items)
        if len(os.args) == 4 {
            listing.go(&shown, fmt.tprintf("%s/%s", os.args[2], os.args[3]))
        }
        print(&shown)
        if os.args[1] == "back-forward" {
            listing.back(&shown)
            print(&shown)
            listing.forward(&shown)
            print(&shown)
        }
    case "extract":
        problem, message := hz.extract(os.args[2], {os.args[3]}, os.args[4], proc "c" (data: rawptr, index: uint, percent: u8, state: hz.State) {}, nil)
        fmt.println(problem == .None ? "ok" : fmt.tprint("problem", problem, message))
    }
}

print :: proc(shown: ^listing.Listing) {
    fmt.println("at", shown.directory)
    for entry in shown.entries {
        fmt.println(entry.is_directory ? "folder" : "file", entry.name)
    }
}
