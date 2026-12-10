// Usage: helper read <topic> <socket>, which prints the ask read from the kippsrv at socket: `kind`,
// `multiple`, `folder`, `name`, `title`, `parent` lines, a `filter NAME GLOB...` line for each and
// `shown N`, or `problem TEXT`. Or helper answer <topic> <socket> <path>..., which checks and publishes
// the paths and prints `answered` or `problem TEXT`. Or helper cancel <topic> <socket>.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../pearuser/src/dialog"

main :: proc() {
    ask, problem, found := dialog.read(os.args[2], os.args[3])
    if !found {
        fmt.println("problem", problem)
        return
    }
    switch os.args[1] {
    case "read":
        fmt.println("kind", dialog.KIND_NAMES[ask.kind])
        fmt.println("multiple", ask.multiple)
        fmt.println("folder", ask.folder.? or_else "none")
        fmt.println("name", ask.name)
        fmt.println("title", ask.title.? or_else "none")
        fmt.println("parent", ask.parent.? or_else "none")
        for filter in ask.filters {
            fmt.println("filter", filter.name, strings.join(filter.globs, " "))
        }
        if shown, filtered := ask.filter_shown.?; filtered {
            fmt.println("shown", shown)
        }
    case "answer":
        if refusal, checked := dialog.check(&ask, os.args[4:]); !checked {
            fmt.println("problem", refusal)
            return
        }
        if refusal, published := dialog.publish(&ask, os.args[4:]); !published {
            fmt.println("problem", refusal)
            return
        }
        fmt.println("answered")
    case "cancel":
        dialog.cancel(&ask)
        fmt.println("cancelled")
    }
}
