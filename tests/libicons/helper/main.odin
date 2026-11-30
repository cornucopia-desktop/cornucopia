// Prints `width height` of the image libicons finds, or exits 1 when it finds nothing.
// Usage: helper path <path> <size>, helper thumbnail <path> <size>, helper name-in <folder> <name> <size>,
// helper type <name> (prints the type), or helper threads <size> <path>... (each path's thumbnail on
// its own thread at once; prints `width height` per path, `none` for one not found).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import icons "libs:libicons/src"

main :: proc() {
    image: icons.Image
    found: bool
    switch os.args[1] {
    case "path":
        size, _ := strconv.parse_int(os.args[3])
        found = icons.by_path(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "thumbnail":
        size, _ := strconv.parse_int(os.args[3])
        found = icons.thumbnail(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "name-in":
        size, _ := strconv.parse_int(os.args[4])
        found = icons.by_name_in(strings.clone_to_cstring(os.args[2]), strings.clone_to_cstring(os.args[3]), i32(size), &image)
    case "type":
        fmt.println(icons.type_of_name(strings.clone_to_cstring(os.args[2])))
        return
    case "threads":
        threads_run()
        return
    }
    if !found {
        os.exit(1)
    }
    fmt.println(image.width, image.height)
    icons.free(&image)
}

Job :: struct {
    path:   cstring,
    size:   i32,
    image:  icons.Image,
    found:  bool,
}

threads_run :: proc() {
    size, _ := strconv.parse_int(os.args[2])
    jobs := make([]Job, len(os.args) - 3)
    workers := make([]^thread.Thread, len(jobs))
    for &job, index in jobs {
        job = {path = strings.clone_to_cstring(os.args[3 + index]), size = i32(size)}
        workers[index] = thread.create_and_start_with_poly_data(&job, proc(job: ^Job) {
            job.found = icons.thumbnail(job.path, job.size, &job.image)
        })
    }
    for &job, index in jobs {
        thread.join(workers[index])
        if job.found {
            fmt.println(job.image.width, job.image.height)
            icons.free(&job.image)
        } else {
            fmt.println("none")
        }
    }
}
