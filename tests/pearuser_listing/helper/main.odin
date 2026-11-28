// Selects paths in a listing that was just read again and not drawn since, as pearuser.listing.select
// does after a run off the frame. Prints `ok` and the selected paths, or `problem <path>`.
// Usage: helper <folder> <path>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../pearuser/src/listing"

main :: proc() {
    shown: listing.Listing
    listing.open(&shown, os.args[1])
    listing.refresh(&shown)
    if missing, selected := listing.select_paths(&shown, os.args[2:]); !selected {
        fmt.println("problem", missing)
        return
    }
    fmt.println("ok")
    fmt.println(strings.join(listing.selected_paths(&shown), "\n"))
}
