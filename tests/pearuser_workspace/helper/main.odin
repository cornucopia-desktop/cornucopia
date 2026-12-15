// Prints the workspace of each path, found with the markers, parents and skip given.
// Usage: helper <markers> <parents> <skip> <path>...; each list is words in one argument.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../pearuser/src/host"

main :: proc() {
    finding := host.Workspace_Finding {
        markers = strings.fields(os.args[1]),
        parents = strings.fields(os.args[2]),
        skip    = strings.fields(os.args[3]),
    }
    for path in os.args[4:] {
        fmt.println(host.document_workspace(finding, path))
    }
}
