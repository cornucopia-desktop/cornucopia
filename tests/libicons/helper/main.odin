// Prints `width height` of icons.by_path's image, or exits 1 when it finds nothing. Usage: helper <path> <size>.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import icons "../../../libicons/src"

main :: proc() {
    image: icons.Image
    size, _ := strconv.parse_int(os.args[2])
    if !icons.by_path(strings.clone_to_cstring(os.args[1]), i32(size), &image) {
        os.exit(1)
    }
    fmt.println(image.width, image.height)
    icons.free(&image)
}
