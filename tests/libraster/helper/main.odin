// Prints `width height` of the image libraster finds, or exits 1 when it finds nothing.
// Usage: helper path <path> <size>, helper thumbnail <path> <size>, helper name-in <folder> <name> <size>,
// helper app <app id> <size>,
// helper file <path> <column> <row> or helper memory <path> <column> <row> (the file at its own size,
// read by libraster or from its bytes; prints `width height rrggbbaa` of that pixel),
// helper type <name> (prints the type), or helper threads <size> <path>... (each path's thumbnail on
// its own thread at once; prints `width height` per path, `none` for one not found), or helper
// stack <count> <size> <images> (red, green, blue squares; prints `width height`, then the
// colors where only the first lies, where the second lies over the third, and in the badge), or
// helper model <path> (prints its triangle count), or helper draw <path> <size> <azimuth> <elevation>
// moving|still <chunk> (white ink, home's scale; prints how many pixels are painted, painted on the
// border, partly covered, distinct opaque colors, 1 when every opaque one is a gray, and a hash).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import raster "libs:libraster/src"

main :: proc() {
    image: raster.Image
    found: bool
    switch os.args[1] {
    case "path":
        size, _ := strconv.parse_int(os.args[3])
        found = raster.icon_by_path(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "thumbnail":
        size, _ := strconv.parse_int(os.args[3])
        found = raster.thumbnail(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "app":
        size, _ := strconv.parse_int(os.args[3])
        found = raster.icon_by_app(strings.clone_to_cstring(os.args[2]), i32(size), &image)
    case "name-in":
        size, _ := strconv.parse_int(os.args[4])
        found = raster.icon_by_name_in(strings.clone_to_cstring(os.args[2]), strings.clone_to_cstring(os.args[3]), i32(size), &image)
    case "file", "memory":
        whole_run()
        return
    case "type":
        fmt.println(raster.type_of_name(strings.clone_to_cstring(os.args[2])))
        return
    case "threads":
        threads_run()
        return
    case "stack":
        stack_run()
        return
    case "draw":
        draw_run()
        return
    case "model":
        model := raster.model_open(strings.clone_to_cstring(os.args[2]))
        if model == nil {
            os.exit(1)
        }
        fmt.println(raster.model_triangle_count(model))
        raster.model_close(model)
        return
    }
    if !found {
        os.exit(1)
    }
    fmt.println(image.width, image.height)
    raster.free(&image)
}

whole_run :: proc() {
    image: raster.Image
    found: bool
    if os.args[1] == "file" {
        found = raster.image_by_file(strings.clone_to_cstring(os.args[2]), &image)
    } else {
        bytes, problem := os.read_entire_file_from_path(os.args[2], context.allocator)
        found = problem == nil && raster.image_by_memory(raw_data(bytes), uint(len(bytes)), &image)
    }
    if !found {
        os.exit(1)
    }
    column, _ := strconv.parse_int(os.args[3])
    row, _ := strconv.parse_int(os.args[4])
    bytes := transmute([4]u8)image.pixels[row * int(image.width) + column]
    fmt.printfln("%d %d %02x%02x%02x%02x", image.width, image.height, bytes[0], bytes[1], bytes[2], bytes[3])
    raster.free(&image)
}

Job :: struct {
    path:   cstring,
    size:   i32,
    image:  raster.Image,
    found:  bool,
}

threads_run :: proc() {
    size, _ := strconv.parse_int(os.args[2])
    jobs := make([]Job, len(os.args) - 3)
    workers := make([]^thread.Thread, len(jobs))
    for &job, index in jobs {
        job = {path = strings.clone_to_cstring(os.args[3 + index]), size = i32(size)}
        workers[index] = thread.create_and_start_with_poly_data(&job, proc(job: ^Job) {
            job.found = raster.thumbnail(job.path, job.size, &job.image)
        })
    }
    for &job, index in jobs {
        thread.join(workers[index])
        if job.found {
            fmt.println(job.image.width, job.image.height)
            raster.free(&job.image)
        } else {
            fmt.println("none")
        }
    }
}

SQUARE_COLORS := [3]u32{0xff0000ff, 0xff00ff00, 0xffff0000}  // red, green, blue: RGBA bytes
BADGE :: 0xff332211  // bytes 11 22 33 ff
INK :: 0xffffffff

stack_run :: proc() {
    count, _ := strconv.parse_i64(os.args[2])
    size, _ := strconv.parse_int(os.args[3])
    image_count, _ := strconv.parse_int(os.args[4])
    pixels: [3][16 * 16]u32
    squares: [3]raster.Image
    for &square, index in squares {
        for &pixel in pixels[index] {
            pixel = SQUARE_COLORS[index]
        }
        square = {16, 16, raw_data(pixels[index][:])}
    }
    stack: raster.Image
    if !raster.stack(raw_data(squares[:]), i32(image_count), count, BADGE, INK, i32(size), &stack) {
        os.exit(1)
    }
    step := size / 8
    box := size - step * 2
    badge := size * 2 / 5
    at :: proc(stack: raster.Image, column, row: int) -> string {
        bytes := transmute([4]u8)stack.pixels[row * int(stack.width) + column]
        return fmt.tprintf("%02x%02x%02x%02x", bytes[0], bytes[1], bytes[2], bytes[3])
    }
    fmt.println(stack.width, stack.height, at(stack, step + 1, step + 1), at(stack, box + step / 2, step * 2 + 4), at(stack, size - 3, size - badge / 2))
    raster.free(&stack)
}

draw_run :: proc() {
    model := raster.model_open(strings.clone_to_cstring(os.args[2]))
    if model == nil {
        os.exit(1)
    }
    size, _ := strconv.parse_int(os.args[3])
    azimuth, _ := strconv.parse_f32(os.args[4])
    elevation, _ := strconv.parse_f32(os.args[5])
    chunk, _ := strconv.parse_i64(os.args[7])
    view := raster.model_home(model, i32(size), i32(size))
    view.azimuth, view.elevation = azimuth, elevation
    pixels := make([]u32, max(size * size, 1))
    INK :: 0xffffffff
    drawn: bool
    if os.args[6] == "moving" {
        drawn = raster.model_draw_moving(model, view, INK, i32(size), i32(size), raw_data(pixels))
    } else {
        still := raster.still_begin(model, view, INK, i32(size), i32(size))
        drawn = still != nil
        for drawn && !raster.still_step(still, chunk) {}
        drawn = drawn && raster.still_resolve(still, raw_data(pixels))
        raster.still_end(still)
    }
    if !drawn {
        os.exit(1)
    }
    painted, border, partial, gray := 0, 0, 0, 1
    colors: map[u32]bool
    hash: u64 = 14695981039346656037
    for pixel, at in pixels {
        hash = (hash ~ u64(pixel)) * 1099511628211
        alpha := pixel >> 24
        if alpha == 0 {
            continue
        }
        painted += 1
        column, row := at % size, at / size
        if column == 0 || row == 0 || column == size - 1 || row == size - 1 {
            border += 1
        }
        if alpha < 255 {
            partial += 1
            continue
        }
        colors[pixel] = true
        if pixel & 0xff != (pixel >> 8) & 0xff || pixel & 0xff != (pixel >> 16) & 0xff {
            gray = 0
        }
    }
    fmt.println(painted, border, partial, len(colors), gray, hash)
    raster.model_close(model)
}
