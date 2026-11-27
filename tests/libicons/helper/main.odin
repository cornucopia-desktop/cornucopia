// Prints `width height` of the image libicons finds, or exits 1 when it finds nothing.
// Usage: helper path <path> <size>, or helper name-in <folder> <name> <size>.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import icons "../../../libicons/src"

main :: proc() {
    image: icons.Image
    found: bool
    switch os.args[1] {
    case "path":
        size, _ := strconv.parse_int(os.args[3])
        found = icons.by_path(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "name-in":
        size, _ := strconv.parse_int(os.args[4])
        found = icons.by_name_in(strings.clone_to_cstring(os.args[2]), strings.clone_to_cstring(os.args[3]), i32(size), &image)
    }
    if !found {
        os.exit(1)
    }
    fmt.println(image.width, image.height)
    icons.free(&image)
}
