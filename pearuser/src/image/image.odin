// An image file in a tab, decoded by stb_image, shown whole in the area.
package image

import "core:fmt"
import "core:strings"
import ui "../../../libsc2ui/src"
import mu "../../../vendor/microui"
import stbi "vendor:stb/image"

Image :: struct {
    path:          string,
    width, height: int,
    pixels:        []u8,  // RGBA, from stb
}

// false when stb cannot read it.
open :: proc(image: ^Image, path: string) -> (problem: string, ok: bool) {
    width, height, channels: i32
    pixels := stbi.load(strings.clone_to_cstring(path, context.temp_allocator), &width, &height, &channels, 4)
    if pixels == nil {
        return string(stbi.failure_reason()), false
    }
    image.path = strings.clone(path)
    image.width, image.height = int(width), int(height)
    image.pixels = pixels[:width * height * 4]
    return "", true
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
    key := fmt.tprintf("%s %dx%d", image.path, room_width, room_height)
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
    target := pixels[(top * room_width + left) * 4:]
    stbi.resize_uint8(raw_data(image.pixels), i32(image.width), i32(image.height), 0, raw_data(target), i32(width), i32(height), i32(room_width * 4), 4)
}

// Lines carry an image as PAM, encoded to the file's own format only on save.
// (hole image-pam :tags pearuser :sev gap) an image cannot be a line's source or sink.
pam_write :: proc(image: ^Image) -> []u8 {
    return nil
}

pam_read :: proc(image: ^Image, pam: []u8) -> (ok: bool) {
    return false
}
