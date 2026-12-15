// An image file in a tab, decoded by libraster's stb_image, shown whole in the area.
package image

import "core:fmt"
import "core:strings"
import raster "libs:libraster/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

Image :: struct {
    // (hole path-fixed) path cloned per open; a Path.
    path:          string,
    width, height: int,
    pixels:        []u8,  // RGBA
}

// Its size in pixels. Temp-allocated.
status :: proc(image: ^Image) -> string {
    return fmt.tprintf("%d × %d", image.width, image.height)
}

// false when stb_image cannot read it.
open :: proc(image: ^Image, path: string) -> (ok: bool) {
    decoded: raster.Image
    raster.image_by_file(strings.clone_to_cstring(path, context.temp_allocator), &decoded) or_return
    adopt(image, path, decoded)
    return true
}

// Its thumbnail at about size pixels, from the shared cache or made. false when it has none.
open_thumbnail :: proc(image: ^Image, path: string, size: i32) -> (ok: bool) {
    decoded: raster.Image
    raster.thumbnail(strings.clone_to_cstring(path, context.temp_allocator), size, &decoded) or_return
    adopt(image, path, decoded)
    return true
}

@(private = "file")
adopt :: proc(image: ^Image, path: string, decoded: raster.Image) {
    image.path = strings.clone(path)
    image.width, image.height = int(decoded.width), int(decoded.height)
    image.pixels = ([^]u8)(decoded.pixels)[:image.width * image.height * 4]
}

close :: proc(image: ^Image) {
    decoded := raster.Image{i32(image.width), i32(image.height), ([^]u32)(raw_data(image.pixels))}
    raster.free(&decoded)
    delete(image.path)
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
    room_width, room_height := int(area.w) * cell_width, int(area.h) * cell_height
    key := fmt.tprintf("%s %dx%d %dx%d", image.path, image.width, image.height, room_width, room_height)  // a thumbnail is not the whole image
    stored, found := ui.picture_find(app, key)
    if !found {
        pixels: []u8
        ok: bool
        if stored, pixels, ok = ui.picture_store(app, key, room_width, room_height); !ok {
            return
        }
        paint(image, pixels, room_width, room_height)
    }
    ui.picture_draw(app, area, stored)
}

@(private = "file")
paint :: proc(image: ^Image, pixels: []u8, room_width, room_height: int) {
    scale := min(1, f64(room_width) / f64(image.width), f64(room_height) / f64(image.height))
    width, height := max(int(f64(image.width) * scale), 1), max(int(f64(image.height) * scale), 1)
    left, top := (room_width - width) / 2, (room_height - height) / 2
    for &byte in pixels {
        byte = 0  // see-through around it
    }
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
