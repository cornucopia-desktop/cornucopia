// Usage: helper <path>..., which follows each path in turn at once, as a cursor moving fast does,
// then waits for the last one's preview and prints what it shows: `folder <entries>`,
// `image <width>x<height>`, `text <bytes> <first line>`, `model`, `unshown` or `unreadable <problem>`, then
// `shown <path>`. A preview of an earlier path landing first prints `stale <path>`.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import "../../../pearuser/src/image"
import "../../../pearuser/src/listing"
import "../../../pearuser/src/preview"

main :: proc() {
    shown: preview.Preview
    for path in os.args[1:] {
        preview.follow(&shown, path, 64)
    }
    deadline := time.tick_now()
    for time.tick_since(deadline) < 10 * time.Second {
        preview.take(&shown)
        if landed, has := &shown.shown.?; has {
            path := ui.path_string(&landed.path)
            if path != os.args[len(os.args) - 1] {
                fmt.println("stale", path)
            }
            body_print(landed.body)
            fmt.println("shown", path)
            break
        }
        time.sleep(5 * time.Millisecond)
    }
    preview.close(&shown)
}

body_print :: proc(body: preview.Body) {
    switch body in body {
    case preview.Unshown:
        fmt.println("unshown")
    case preview.Unreadable:
        fmt.println("unreadable", os.error_string(body.problem))
    case listing.Listing:
        fmt.println("folder", len(body.entries))
    case image.Image:
        fmt.printfln("image %dx%d", body.width, body.height)
    case preview.Model_View, preview.Large_Model:
        fmt.println("model")
    case preview.Text:
        first, _, _ := strings.partition(body.head, "\n")
        fmt.println("text", len(body.head), first)
    }
}
