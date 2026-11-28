// Selects paths in a listing that was just read again and not drawn since, as a line's `<` does
// after a shell step. Prints `ok` and the selected paths, or `problem <path>`.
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
    if missing, selected := listing.select_paths(&shown, strings.join(os.args[2:], "\n")); !selected {
        fmt.println("problem", missing)
        return
    }
    fmt.println("ok")
    fmt.println(listing.selected_paths(&shown))
}
