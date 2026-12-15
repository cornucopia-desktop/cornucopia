// Asks libsc2ui's thumbnail workers for each path. Usage: helper answers <size> <path>..., which
// prints `<path> <width> <height>` or `<path> none` as each answer comes, or helper close <size>
// <path>..., which closes the workers right after asking and prints `closed`.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import ui "libs:libsc2ui/src"

thumbnails: ui.Thumbnails

main :: proc() {
    size, _ := strconv.parse_int(os.args[2])
    paths := os.args[3:]
    for path in paths {
        ui.thumbnail_ask(&thumbnails, path, i32(size))
    }
    if os.args[1] == "close" {
        ui.thumbnails_close(&thumbnails)
        fmt.println("closed")
        return
    }
    answered := 0
    for answered < len(paths) {
        answers := ui.thumbnail_answers_take(&thumbnails)
        for &answer in answers {
            if image, has_image := answer.image.?; has_image {
                fmt.println(ui.path_string(&answer.request.path), image.width, image.height)
            } else {
                fmt.println(ui.path_string(&answer.request.path), "none")
            }
            ui.thumbnail_answer_free(&answer)
        }
        answered += len(answers)
        delete(answers)
        time.sleep(time.Millisecond)
    }
    ui.thumbnails_close(&thumbnails)
}
