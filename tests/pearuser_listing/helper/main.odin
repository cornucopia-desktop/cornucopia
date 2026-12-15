// Usage: helper select <folder> <path>..., which selects paths in a listing that was just read again
// and not drawn since, as pearuser.listing.select does after a run off the frame, and prints `ok` and
// the selected paths, or `problem <path>`. Or helper entries <folder>, which prints each entry in
// order, `folder <name>` or `file <name>`, or `problem <text>`. Or helper spots <folder> <step>...,
// each step `go:PATH`, `up`, `back`, `forward`, `cursor:NAME`, `refresh` or `new:PATH` (a listing of
// its own, as a new tab's), which prints the entry at the cursor after each. Or helper tree <folder>
// <step>..., each step `toggle:PATH`, `cursor:PATH` or `refresh`, which prints after each the
// root, each row its depth in spaces then its name and any problem, and `cursor NAME`. Or helper
// globs <folder> <glob>..., which prints the entries as entries does, those globs set and then
// none set, a `none` line between.
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"
import "../../../pearuser/src/listing"

entries_print :: proc(shown: ^listing.Listing) {
    for entry in shown.entries {
        fmt.println(entry.is_directory ? "folder" : "file", entry.name)
    }
}

main :: proc() {
    if os.args[1] == "tree" {
        tree_steps(os.args[2], os.args[3:])
        return
    }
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
    case "globs":
        listing.globs_set(&shown, os.args[3:])
        entries_print(&shown)
        fmt.println("none")
        listing.globs_set(&shown, nil)
        entries_print(&shown)
    case "entries":
        if shown.problem != nil {
            fmt.println("problem", os.error_string(shown.problem))
            return
        }
        entries_print(&shown)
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

tree_steps :: proc(root: string, steps: []string) {
    tree: listing.Tree
    listing.tree_open(&tree, root)
    for step in steps {
        switch {
        case strings.has_prefix(step, "toggle:"):
            listing.tree_toggle(&tree, step[7:])
        case strings.has_prefix(step, "cursor:"):
            for row, index in tree.rows {
                if row.path == step[7:] {
                    ui.list_cursor_put(&tree.list, index)
                }
            }
        case step == "refresh":
            listing.tree_refresh(&tree)
        }
        fmt.println("root", ui.path_string(&tree.root))
        for row in tree.rows {
            problem := row.problem != nil ? fmt.tprintf(" problem %s", os.error_string(row.problem)) : ""
            fmt.printfln("%s%s%s", strings.repeat(" ", row.depth), filepath.base(row.path), problem)
        }
        cursor, _ := listing.tree_cursor_path(&tree)
        fmt.println("cursor", filepath.base(cursor))
    }
}
