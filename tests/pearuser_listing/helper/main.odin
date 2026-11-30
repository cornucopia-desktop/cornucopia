// Usage: helper select <folder> <path>..., which selects paths in a listing that was just read again
// and not drawn since, as pearuser.listing.select does after a run off the frame, and prints `ok` and
// the selected paths, or `problem <path>`. Or helper entries <folder>, which prints each entry in
// order, `folder <name>` or `file <name>`, or `problem <text>`.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../pearuser/src/listing"

main :: proc() {
    shown: listing.Listing
    listing.open(&shown, os.args[2])
    switch os.args[1] {
    case "select":
        listing.refresh(&shown)
        if missing, selected := listing.select_paths(&shown, os.args[3:]); !selected {
            fmt.println("problem", missing)
            return
        }
        fmt.println("ok")
        fmt.println(strings.join(listing.selected_paths(&shown), "\n"))
    case "entries":
        if shown.problem != nil {
            fmt.println("problem", os.error_string(shown.problem))
            return
        }
        for entry in shown.entries {
            fmt.println(entry.is_directory ? "folder" : "file", entry.name)
        }
    }
}
