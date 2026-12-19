// An image file in a tab, decoded by libraster's stb_image, shown whole in the area. It is read and
// shrunk off the UI thread.
package image

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import raster "libs:libraster/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

Image :: struct {
    path:          ui.Path,
    width, height: int,   // 0 until it is read
    pixels:        []u8,  // RGBA; nil until it is read
    unreadable:    bool,
    painted:       Painted,  // the newest, shown scaled while one of a new size is made
    work:          ^Work,    // one at a time
}

// The image shrunk into a room of this size in pixels, see-through around it.
Painted :: struct {
    width, height: int,
    pixels:        []u8,  // RGBA
}

// Until done is set, only its thread touches it.
Work :: struct {
    image:  Image,  // read first when it has no pixels
    done:   bool,
    thread: ^thread.Thread,
}

// Its size in pixels. Temp-allocated.
status :: proc(image: ^Image) -> string {
    if image.pixels == nil {
        return image.unreadable ? "" : "reading…"
    }
    return fmt.tprintf("%d × %d", image.width, image.height)
}

// Read once it is drawn.
open :: proc(image: ^Image, path: string) {
    ui.path_set(&image.path, path)
}

// Its thumbnail at about size pixels, from the shared cache or made. false when it has none.
open_thumbnail :: proc(image: ^Image, path: string, size: i32) -> (ok: bool) {
    decoded: raster.Image
    raster.thumbnail(strings.clone_to_cstring(path, context.temp_allocator), size, &decoded) or_return
    ui.path_set(&image.path, path)
    adopt(image, decoded)
    return true
}

@(private = "file")
adopt :: proc(image: ^Image, decoded: raster.Image) {
    image.width, image.height = int(decoded.width), int(decoded.height)
    image.pixels = ([^]u8)(decoded.pixels)[:image.width * image.height * 4]
}

// Waits for its work to end.
close :: proc(image: ^Image) {
    if image.work != nil {
        work_take(image)
    }
    delete(image.painted.pixels)
    decoded := raster.Image{i32(image.width), i32(image.height), ([^]u32)(raw_data(image.pixels))}
    raster.free(&decoded)
}

// Shrunk to fit and never grown, centered. The stored image covers the whole area, so the host's
// scale to the cells leaves it undistorted.
draw :: proc(app: ^ui.App, image: ^Image) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    cell_width, cell_height := int(app.screen.cell_width), int(app.screen.cell_height)
    if cell_width == 0 || area.w <= 0 || area.h <= 0 {
        return
    }
    if image.work != nil && sync.atomic_load(&image.work.done) {
        work_take(image)
    }
    if image.unreadable {
        mu.draw_text(ctx, nil, ui.label_cut(fmt.tprintf("cannot read %s as an image", ui.path_string(&image.path)), int(area.w)), {area.x, area.y}, ctx.style.colors[.TEXT])
        return
    }
    room_width, room_height := int(area.w) * cell_width, int(area.h) * cell_height
    painted := image.painted
    if image.work == nil && (painted.width != room_width || painted.height != room_height) {
        work_start(image, room_width, room_height)
    }
    if painted.pixels == nil {
        return
    }
    key := fmt.tprintf("%s %dx%d %dx%d", ui.path_string(&image.path), image.width, image.height, painted.width, painted.height)  // a thumbnail is not the whole image
    stored, found := ui.picture_find(app, key)
    if !found {
        pixels: []u8
        ok: bool
        if stored, pixels, ok = ui.picture_store(app, key, painted.width, painted.height); !ok {
            return
        }
        copy(pixels, painted.pixels)
    }
    ui.picture_draw(app, area, stored)
}

@(private = "file")
work_start :: proc(image: ^Image, room_width, room_height: int) {
    work := new(Work)
    work.image = image^
    work.image.painted = {width = room_width, height = room_height}
    work.thread = thread.create_and_start_with_poly_data(work, proc(work: ^Work) {
        image := &work.image
        if image.pixels == nil {
            decoded: raster.Image
            image.unreadable = !raster.image_by_file(strings.clone_to_cstring(ui.path_string(&image.path), context.temp_allocator), &decoded)
            adopt(image, decoded)
        }
        if !image.unreadable {
            paint(image)
        }
        free_all(context.temp_allocator)
        sync.atomic_store(&work.done, true)
        ui.wake()
    })
    image.work = work
}

// Once its thread ends, what it read and painted is image's.
@(private = "file")
work_take :: proc(image: ^Image) {
    work := image.work
    thread.destroy(work.thread)  // joins it
    delete(image.painted.pixels)
    image^ = work.image
    free(work)
}

// Into a new painted of its size.
@(private = "file")
paint :: proc(image: ^Image) {
    room_width, room_height := image.painted.width, image.painted.height
    pixels := make([]u8, room_width * room_height * 4)  // zeroed: see-through around it
    image.painted.pixels = pixels
    scale := min(1, f64(room_width) / f64(image.width), f64(room_height) / f64(image.height))
    width, height := max(int(f64(image.width) * scale), 1), max(int(f64(image.height) * scale), 1)
    left, top := (room_width - width) / 2, (room_height - height) / 2
    // each pixel shown is the average of the box of the image's pixels under it
    for row in 0 ..< height {
        for column in 0 ..< width {
            first_row, last_row := row * image.height / height, max((row + 1) * image.height / height, row * image.height / height + 1)
            first_column, last_column := column * image.width / width, max((column + 1) * image.width / width, column * image.width / width + 1)
            sums: [4]int
            for source_row in first_row ..< last_row {
                for source_column in first_column ..< last_column {
                    source := image.pixels[(source_row * image.width + source_column) * 4:]
                    for channel in 0 ..< 4 {
                        sums[channel] += int(source[channel])
                    }
                }
            }
            count := (last_row - first_row) * (last_column - first_column)
            target := pixels[((top + row) * room_width + left + column) * 4:]
            for channel in 0 ..< 4 {
                target[channel] = u8(sums[channel] / count)
            }
        }
    }
}

// Lines carry an image as PAM, encoded to the file's own format only on save.
// (hole image-pam :tags pearuser :sev gap) an image cannot be a line's source or sink.
pam_write :: proc(image: ^Image) -> []u8 {
    return nil
}

pam_read :: proc(image: ^Image, pam: []u8) -> (ok: bool) {
    return false
}
