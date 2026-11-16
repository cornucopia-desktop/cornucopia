package ui

import "core:math/bits"
import mu "../vendor/microui"
import "sc2"

// Images drawn by the lib at one image pixel per screen pixel, using sc2's cell_width and
// cell_height. Each takes one node, under its layer's cells.
// (hole ui-glyph-image :tags ui :sev gap) no freetype; nothing renders a glyph to pixels.
// (hole ui-button :tags ui :sev gap :needs (ui-glyph-image)) no square button with a glyph label.

PIXEL_BUDGET :: 256 * 1024 * 1024  // bytes of sc2's pixel area handed out before the cache starts over

// A box: a vertical gradient from top to bottom, a border, and its corners cut.
Box :: struct {
    top, bottom, border: u32,  // RGBA
}

// What an image shows, at its size in pixels; equal keys share one image.
Image_Key :: struct {
    box:           Box,
    width, height: int,
    line:          int,  // border width in pixels
}

Image :: struct {
    offset:        int,  // bytes into sc2's pixels
    width, height: int,
    sequence:      u32,  // new each time the pixels are written
}

Images :: struct {
    stored:      map[Image_Key]Image,
    used:        int,
    sequence:    u32,
    cell:        [2]u16,          // the cell size the stored images were drawn for
    drawn:       [dynamic]Image,  // this frame's, by the id in each image command
}

// Starts a frame; a new cell size or a full pixel area starts the cache over.
images_begin :: proc(images: ^Images, screen: ^sc2.Screen) {
    clear(&images.drawn)
    cell := [2]u16{screen.cell_width, screen.cell_height}
    if cell != images.cell || images.used > PIXEL_BUDGET / 2 {
        clear(&images.stored)
        images.used = 0
        images.cell = cell
    }
}

// Draws box over rect's cells this frame.
box :: proc(state: ^State, rect: mu.Rect, look: Box) {
    screen, images := state.app.screen, &state.images
    if screen.cell_width == 0 || rect.w <= 0 || rect.h <= 0 {
        return
    }
    key := Image_Key {
        box = look,
        width = int(rect.w) * int(screen.cell_width),
        height = int(rect.h) * int(screen.cell_height),
        line = max(1, int(screen.cell_height) / 20),
    }
    image, known := images.stored[key]
    if !known {
        size := key.width * key.height * 4
        if images.used + size > PIXEL_BUDGET {
            return
        }
        images.sequence += 1
        image = {offset = images.used, width = key.width, height = key.height, sequence = images.sequence}
        images.used += size
        box_paint(([^]u32)(&screen.pixels[image.offset])[:key.width * key.height], key)
        images.stored[key] = image
    }
    append(&images.drawn, image)
    mu.draw_image(&state.ctx, rect, u32(len(images.drawn) - 1))
}

box_paint :: proc(pixels: []u32, key: Image_Key) {
    width, height, line := key.width, key.height, key.line
    border := pixel(key.box.border)
    for row in 0 ..< height {
        fill := pixel(mix(key.box.top, key.box.bottom, row, max(height - 1, 1)))
        for column in 0 ..< width {
            side := column < line || column >= width - line
            end := row < line || row >= height - line
            pixels[row * width + column] = side && end ? 0 : side || end ? border : fill
        }
    }
}

// microui draws every control's background here: buttons and inputs become boxes. Highlights and
// borders lean toward the text color, which stands out from the background in any theme; inputs
// lean toward the window color at the top, so they look sunken.
draw_frame :: proc(ctx: ^mu.Context, rect: mu.Rect, colorid: mu.Color_Type) {
    state := container_of(ctx, State, "ctx")
    color := color_word(ctx.style.colors[colorid])
    text := color_word(ctx.style.colors[.TEXT])
    window := color_word(ctx.style.colors[.WINDOW_BG])
    #partial switch colorid {
    case .BUTTON, .BUTTON_HOVER, .BUTTON_FOCUS:
        box(state, rect, {top = mix(color, text, 1, 4), bottom = color, border = mix(color, text, 1, 2)})
    case .BASE, .BASE_HOVER, .BASE_FOCUS:
        box(state, rect, {top = mix(color, window, 1, 2), bottom = color, border = mix(color, text, 1, 3)})
    case:
        mu.draw_rect(ctx, rect, ctx.style.colors[colorid])
    }
}

// first, part of the way to second: numerator over denominator.
mix :: proc(first, second: u32, numerator, denominator: int) -> u32 {
    result: u32
    for shift := u32(0); shift < 32; shift += 8 {
        from, to := int(first >> shift & 0xff), int(second >> shift & 0xff)
        result |= u32(from + (to - from) * numerator / denominator) << shift
    }
    return result
}

// 0xRRGGBBAA to sc2's pixel: R, G, B, A in memory.
pixel :: proc(color: u32) -> u32 {
    return bits.byte_swap(color)
}
