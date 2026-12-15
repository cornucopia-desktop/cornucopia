// Reads an archive as pearuser's listing does. Prints `ok` or `problem <kind>`, then for each place
// the listing shows: `at <folder>`, then its entries, `folder ` or `file ` before each.
// Usage: helper list <archive> [<path in it>]   its root, or there
//        helper back-forward <archive>          its root, back out of it, forward into it again
//        helper sizes <archive>                 `<bytes> <path>` for each item
//        helper extract <archive> <path in it> <folder> [<password>]
//        helper extract-paths <folder> <path>...  each path's copy on disk, a line each
//        helper extract-into <folder> <path>...   where each is now, a line each
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "../../../pearuser/src/archive"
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
        listing.archive_enter(&shown, os.args[2], items, os.args[2])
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
    case "sizes":
        items, _ := hz.list(os.args[2])
        for item in items {
            fmt.println(item.size, item.path)
        }
    case "extract":
        report :: proc "c" (data: rawptr, index: uint, percent: u8, state: hz.State) {}
        problem: hz.Error
        if len(os.args) == 6 {
            problem, _ = hz.extract_with_password(os.args[2], os.args[5], {os.args[3]}, os.args[4], report, nil)
        } else {
            problem, _ = hz.extract(os.args[2], {os.args[3]}, os.args[4], report, nil)
        }
        fmt.println(problem == .None ? "ok" : fmt.tprint("problem", problem))
    case "extract-paths":
        extracted, failure, ok := archive.paths_extract(os.args[3:], os.args[2], &archive.Passwords{})
        if !ok {
            fmt.println("problem", failure.problem)
            return
        }
        fmt.println("ok")
        for path in extracted {
            fmt.println(path)
        }
    case "extract-into":
        placed, failure, ok := archive.extract_into(os.args[3:], os.args[2], &archive.Passwords{})
        if !ok {
            fmt.println("problem", failure.problem, failure.message)
            return
        }
        fmt.println("ok")
        for path in placed {
            fmt.println(path)
        }
    }
}

print :: proc(shown: ^listing.Listing) {
    fmt.println("at", ui.path_string(&shown.directory))
    for entry in shown.entries {
        fmt.println(entry.is_directory ? "folder" : "file", entry.name)
    }
}
