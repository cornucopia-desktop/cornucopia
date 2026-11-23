package ui

import "core:math/bits"
import "core:strings"
import mu "../vendor/microui"
import "sc2"

// Images drawn by the lib at one image pixel per screen pixel, using sc2's cell_width and
// cell_height. Each takes one node, under its layer's cells.

foreign import glyph_library "build/libsc2ui.a"

@(default_calling_convention = "c")
foreign glyph_library {
    sc2ui_glyph :: proc(path: cstring, codepoint: u32, width, height: i32, coverage: [^]u8) -> bool ---
}

FONT :: "/usr/share/fonts/TTF/DejaVuSansMono.ttf"  // sc2's default, when the app names none

PIXEL_BUDGET :: 256 * 1024 * 1024  // bytes of sc2's pixel area handed out before the cache starts over

// A box: a vertical gradient from top to bottom, a border, and its corners cut.
Box :: struct {
    top, bottom, border: u32,  // RGBA
}

// What an image shows, at its size in pixels; equal keys share one image.
Image_Key :: struct {
    box:           Box,
    glyph:         rune,  // 0 for none; drawn as large as fits inside the border
    ink:           u32,   // the glyph's RGBA
    width, height: int,
    line:          int,   // border width in pixels
}

Image :: struct {
    offset:        int,  // bytes into sc2's pixels
    width, height: int,
    sequence:      u32,  // new each time the pixels are written
}

Images :: struct {
    stored:      map[Image_Key]Image,
    icons:       map[string]Image,  // by icon_key; an Image with no width when nothing was found
    used:        int,
    sequence:    u32,
    cell:        [2]u16,          // the cell size the stored images were drawn for
    font:        string,          // and the glyph font
    drawn:       [dynamic]Image,  // this frame's, by the id in each image command
}

// Starts a frame; a new cell size, a new font or a full pixel area starts the cache over.
images_begin :: proc(images: ^Images, app: ^App) {
    clear(&images.drawn)
    cell := [2]u16{app.screen.cell_width, app.screen.cell_height}
    theme_font := container_of(app.ctx, State, "ctx").theme.font
    font := theme_font != "" ? theme_font : app.font != "" ? app.font : FONT
    if cell != images.cell || font != images.font || images.used > PIXEL_BUDGET / 2 {
        clear(&images.stored)
        for key in images.icons {
            delete(key)
        }
        clear(&images.icons)
        images.used = 0
        images.cell = cell
        delete(images.font)
        images.font = strings.clone(font)
    }
}

// Draws box over rect's cells this frame, with glyph on it in ink.
box :: proc(state: ^State, rect: mu.Rect, look: Box, glyph: rune = 0, ink: u32 = 0) {
    screen, images := state.app.screen, &state.images
    if screen.cell_width == 0 || rect.w <= 0 || rect.h <= 0 {
        return
    }
    key := Image_Key {
        box = look, glyph = glyph, ink = ink,
        width = int(rect.w) * int(screen.cell_width),
        height = int(rect.h) * int(screen.cell_height),
        line = max(1, int(screen.cell_height) / 20),
    }
    image, known := images.stored[key]
    if !known {
        pixels: []u32
        stored: bool
        if image, pixels, stored = image_store(images, screen, key.width, key.height); !stored {
            return
        }
        box_paint(pixels, key)
        if glyph != 0 {
            glyph_paint(pixels, key, images.font)
        }
        images.stored[key] = image
    }
    append(&images.drawn, image)
    mu.draw_image(&state.ctx, rect, u32(len(images.drawn) - 1))
}

// Room for a new image in sc2's pixel area; false when the budget is spent.
image_store :: proc(images: ^Images, screen: ^sc2.Screen, width, height: int) -> (image: Image, pixels: []u32, ok: bool) {
    size := width * height * 4
    if images.used + size > PIXEL_BUDGET {
        return
    }
    images.sequence += 1
    image = {offset = images.used, width = width, height = height, sequence = images.sequence}
    images.used += size
    return image, ([^]u32)(&screen.pixels[image.offset])[:width * height], true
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

// The glyph inside the border with a border's width of space around it, blended in by coverage.
glyph_paint :: proc(pixels: []u32, key: Image_Key, font: string) {
    margin := key.line * 2
    width, height := key.width - margin * 2, key.height - margin * 2
    if width <= 0 || height <= 0 {
        return
    }
    coverage := make([]u8, width * height, context.temp_allocator)
    if !sc2ui_glyph(strings.clone_to_cstring(font, context.temp_allocator), u32(key.glyph), i32(width), i32(height), raw_data(coverage)) {
        return
    }
    for row in 0 ..< height {
        for column in 0 ..< width {
            amount := int(coverage[row * width + column])
            target := &pixels[(row + margin) * key.width + column + margin]
            target^ = pixel(mix(pixel(target^), key.ink, amount, 255))
        }
    }
}

// A square button, 2 cells wide and 1 tall in a row laid out for it, its label one glyph drawn
// larger than text. Clicks and shades follow microui's own button.
// lit for a toggle that is on; selected for the one the keyboard is on.
glyph_button :: proc(app: ^App, glyph: rune, lit := false, selected := false) -> (result: mu.Result_Set) {
    id := mu.get_id(app.ctx, uintptr(glyph))
    rect: mu.Rect
    look: Box
    ink: mu.Color
    result, rect, look, ink = button_control(app.ctx, id, lit, selected)
    box(container_of(app.ctx, State, "ctx"), rect, look, glyph, color_word(ink))
    return
}

// A button as wide as its layout gives it, its text in cells over the box from the left.
text_button :: proc(app: ^App, text: string, lit := false, selected := false) -> (result: mu.Result_Set) {
    id := mu.get_id(app.ctx, text)
    rect: mu.Rect
    look: Box
    ink: mu.Color
    result, rect, look, ink = button_control(app.ctx, id, lit, selected)
    box(container_of(app.ctx, State, "ctx"), rect, look)
    mu.draw_text(app.ctx, nil, text, {rect.x + 1, rect.y}, ink)
    return
}

// What both buttons share: the click, and the shade. Lit is inverted: the text color fills it and
// the label takes the window's.
@(private = "file")
button_control :: proc(ctx: ^mu.Context, id: mu.Id, lit, selected: bool) -> (result: mu.Result_Set, rect: mu.Rect, look: Box, ink: mu.Color) {
    rect = mu.layout_next(ctx)
    mu.update_control(ctx, id, rect)
    if ctx.mouse_pressed_bits == {.LEFT} && ctx.focus_id == id {
        result += {.SUBMIT}
    }
    colorid := ctx.focus_id == id ? mu.Color_Type.BUTTON_FOCUS : ctx.hover_id == id || selected ? .BUTTON_HOVER : .BUTTON
    look, ink = button_look(ctx, colorid), ctx.style.colors[.TEXT]
    if lit {
        text := color_word(ink)
        look = {top = text, bottom = mix(text, look.bottom, 1, 4), border = text}
        ink = ctx.style.colors[.WINDOW_BG]
    }
    return
}

button_look :: proc(ctx: ^mu.Context, colorid: mu.Color_Type) -> Box {
    color, text := color_word(ctx.style.colors[colorid]), color_word(ctx.style.colors[.TEXT])
    return {top = mix(color, text, 1, 4), bottom = color, border = mix(color, text, 1, 2)}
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
        box(state, rect, button_look(ctx, colorid))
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
