// Usage: helper select <folder> <path>..., which selects paths in a listing that was just read again
// and not drawn since, as pearuser.listing.select does after a run off the frame, and prints `ok` and
// the selected paths, or `problem <path>`. Or helper entries <folder>, which prints each entry in
// order, `folder <name>` or `file <name>`, or `problem <text>`. Or helper spots <folder> <step>...,
// each step `go:PATH`, `up`, `back`, `forward`, `cursor:NAME`, `refresh` or `new:PATH` (a listing of
// its own, as a new tab's), which prints the entry at the cursor after each.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"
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
    case "spots":
        for step in os.args[3:] {
            switch {
            case strings.has_prefix(step, "go:"):
                listing.go(&shown, step[3:])
            case step == "up":
                listing.up(&shown)
            case step == "back":
                listing.back(&shown)
            case step == "forward":
                listing.forward(&shown)
            case strings.has_prefix(step, "cursor:"):
                for entry, index in shown.entries {
                    if entry.name == step[7:] {
                        ui.list_cursor_put(&shown.list, index)
                    }
                }
            case step == "refresh":
                listing.refresh(&shown)
            case strings.has_prefix(step, "new:"):
                listing.leave(&shown)
                listing.close(&shown)
                shown = {}
                listing.open(&shown, step[4:])
            }
            fmt.println(shown.entries[shown.list.cursor].name)
        }
    }
}
