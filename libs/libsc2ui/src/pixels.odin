package ui

import "core:fmt"
import "core:math/bits"
import "core:slice"
import "core:strings"
import raster "libs:libraster/src"
import shapes "libs:libshapes/src"
import mu "../../../vendor/microui"
import "sc2"

// Images drawn by the lib at one image pixel per screen pixel, using sc2's cell_width and
// cell_height. Each takes one node, under its layer's cells.

foreign import glyph_library "../build/libsc2ui.a"

@(default_calling_convention = "c")
foreign glyph_library {
    sc2ui_glyph :: proc(path: cstring, codepoint: u32, width, height, line: i32, coverage: [^]u8) -> bool ---
    sc2ui_glyph_built_in :: proc(codepoint: u32, width, height, line: i32, coverage: [^]u8) -> bool ---
}

// The font sc2 draws its cells in, which glyph images take.
Host_Font :: struct {
    kind: u8,      // sc2.FONT_FILE or sc2.FONT_BUILT_IN
    path: string,  // FONT_FILE's
}

PIXEL_BUDGET :: 256 * 1024 * 1024  // bytes of sc2's pixel area handed out before the cache starts over

// A box: a vertical gradient from top to bottom, a border, and its corners cut.
Box :: shapes.Box

// What an image shows, at its size in pixels; equal keys share one image.
Image_Key :: struct {
    kind:          Image_Kind,
    box:           Box,
    glyph:         rune,  // 0 for none; its ink as large as fits inside the border
    ink:           u32,   // the glyph's or the rule's RGBA
    width, height: int,
    line:          int,   // border width in pixels
}

Image_Kind :: enum u8 {
    Box,
    Shadow_Below,  // under a panel: dark over its top half
    Shadow_Above,  // over a panel: dark over its bottom half
    Rule_Top,      // a line along its top
}

Image :: struct {
    offset:        int,  // bytes into sc2's pixels
    width, height: int,
    sequence:      u32,  // new each time the pixels are written
}

Images :: struct {
    stored:      map[Image_Key]Image,
    icons:       map[string]Image,  // an icon over a background, by icon_draw's key; and pictures
    sources:     map[string]Maybe(raster.Image),  // icons as libraster gives them, by icon_source; nil for none found
    types:       map[string]cstring,  // each file name's mime type, which libraster keeps
    paths:       map[string]Path_Icon,  // by path_source
    thumbnails:  Thumbnails,
    used:        int,
    sequence:    u32,
    cell:        [2]u16,          // the cell size the stored images were drawn for
    font:        Host_Font,       // and sc2's font, which glyphs take
    // (hole frame-lists-fixed) drawn regrows each frame; past NODES_MAX none shows, so [NODES_MAX]Image and a count.
    drawn:       [dynamic]Image,  // this frame's, by the id in each image command
}

// A file's icon: its type's until its thumbnail is found.
Path_Icon :: struct {
    type:      cstring,  // kept by libraster
    thumbnail: Thumbnail_State,
}

Thumbnail_State :: enum u8 {
    Asked,
    Found,  // in the sources, under its path_source
    None,   // the file has none, or is not a regular file
}

@(private = "file")
images_clear :: proc(images: ^Images) {
    clear(&images.stored)
    for key in images.icons {
        delete(key)
    }
    clear(&images.icons)
    for key, &found in images.sources {
        delete(key)
        if pixels, has_pixels := &found.?; has_pixels {
            raster.free(pixels)
        }
    }
    clear(&images.sources)
    for key in images.types {
        delete(key)
    }
    clear(&images.types)
    for key in images.paths {
        delete(key)
    }
    clear(&images.paths)
    thumbnail_requests_drop(&images.thumbnails)
    images.used = 0
}

images_free :: proc(images: ^Images) {
    images_clear(images)
    thumbnails_close(&images.thumbnails)
    delete(images.stored)
    delete(images.icons)
    delete(images.sources)
    delete(images.types)
    delete(images.paths)
    delete(images.drawn)
    delete(images.font.path)
}

// Starts a frame; a new cell size, a new font or a full pixel area starts the cache over.
// Thumbnails answered since the last frame are taken.
images_begin :: proc(images: ^Images, app: ^App) {
    clear(&images.drawn)
    cell := [2]u16{app.screen.cell_width, app.screen.cell_height}
    font := Host_Font{kind = app.screen.host_font_kind, path = strings.truncate_to_byte(string(app.screen.host_font_path[:]), 0)}
    if cell != images.cell || font != images.font || images.used > PIXEL_BUDGET / 2 {
        images_clear(images)
        images.cell = cell
        delete(images.font.path)
        images.font = Host_Font{kind = font.kind, path = strings.clone(font.path)}
    }
    answers := thumbnail_answers_take(&images.thumbnails)
    defer delete(answers)
    for &answer in answers {
        source := path_source(answer.request.size, string(answer.request.path))
        shown, known := &images.paths[source]
        if !known || shown.thumbnail != .Asked {
            thumbnail_answer_free(&answer)  // asked before the cache started over
            continue
        }
        image, has_image := answer.image.?
        if !has_image {
            shown.thumbnail = .None
            thumbnail_answer_free(&answer)
            continue
        }
        shown.thumbnail = .Found
        images.sources[strings.clone(source)] = image
        delete(answer.request.path)
    }
}

// Draws box over rect's cells this frame, with glyph on it in ink.
box :: proc(state: ^State, rect: mu.Rect, look: Box, glyph: rune = 0, ink: u32 = 0) {
    screen := state.app.screen
    key := Image_Key {
        box = look, glyph = glyph, ink = ink,
        width = int(rect.w) * int(screen.cell_width),
        height = int(rect.h) * int(screen.cell_height),
        line = int(shapes.line(i32(screen.cell_height))),
    }
    image_draw(state, rect, key, proc(pixels: []u32, key: Image_Key, font: Host_Font) {
        box_paint(pixels, key)
        if key.glyph != 0 {
            glyph_paint(pixels, key, font)
        }
    })
}

// A shadow over rect's cells this frame, cast by a panel beside them.
shadow :: proc(state: ^State, rect: mu.Rect, kind: Image_Kind) {
    screen := state.app.screen
    key := Image_Key{kind = kind, width = int(rect.w) * int(screen.cell_width), height = int(rect.h) * int(screen.cell_height)}
    image_draw(state, rect, key, proc(pixels: []u32, key: Image_Key, _: Host_Font) {
        width, height := i32(key.width), i32(key.height)
        for row in 0 ..< height {
            color: u32
            shown := shapes.shadow_pixel(height, row, key.kind == .Shadow_Below, &color)
            for column in 0 ..< width {
                pixels[row * width + column] = shown ? pixel(color) : 0
            }
        }
    })
}

// A line a border wide along the top of rect's cells this frame, in ink; under it, what is there.
rule :: proc(app: ^App, rect: mu.Rect, ink: u32) {
    screen := app.screen
    key := Image_Key {
        kind = .Rule_Top, ink = ink,
        width = int(rect.w) * int(screen.cell_width),
        height = int(rect.h) * int(screen.cell_height),
        line = int(shapes.line(i32(screen.cell_height))),
    }
    image_draw(container_of(app.ctx, State, "ctx"), rect, key, proc(pixels: []u32, key: Image_Key, _: Host_Font) {
        for &target, index in pixels {
            target = index < key.width * key.line ? pixel(key.ink) : 0
        }
    })
}

// key's image over rect's cells this frame; paint fills its pixels the first time.
@(private = "file")
image_draw :: proc(state: ^State, rect: mu.Rect, key: Image_Key, paint: proc(pixels: []u32, key: Image_Key, font: Host_Font)) {
    screen, images := state.app.screen, &state.images
    if screen.cell_width == 0 || rect.w <= 0 || rect.h <= 0 {
        return
    }
    image, known := images.stored[key]
    if !known {
        pixels: []u32
        stored: bool
        if image, pixels, stored = image_store(images, screen, key.width, key.height); !stored {
            return
        }
        paint(pixels, key, images.font)
        images.stored[key] = image
    }
    append(&images.drawn, image)
    mu.draw_image(&state.ctx, rect, u32(len(images.drawn) - 1))
}

// An image the app paints itself, stored under key until the cache starts over.
picture_find :: proc(app: ^App, key: string) -> (image: Image, found: bool) {
    images := &container_of(app.ctx, State, "ctx").images
    return images.icons[strings.concatenate({"picture ", key}, context.temp_allocator)]
}

// Room for a new one under key, width × height; its pixels, RGBA bytes row by row, are the app's
// to fill. False when the budget is spent.
picture_store :: proc(app: ^App, key: string, width, height: int) -> (image: Image, pixels: []u8, ok: bool) {
    images := &container_of(app.ctx, State, "ctx").images
    words: []u32
    image, words, ok = image_store(images, app.screen, width, height)
    if !ok {
        return
    }
    images.icons[strings.concatenate({"picture ", key})] = image
    return image, slice.to_bytes(words), true
}

// Room for key's next frame, width × height, as a turning model's view is painted again and again:
// two rooms, each frame in the one not drawn last, so the host never reads a picture while it is
// written. Its pixels, RGBA bytes row by row, are the app's to fill. A new size or the cache starting
// over makes new rooms. False when the budget is spent.
picture_next_frame :: proc(app: ^App, key: string, width, height: int) -> (image: Image, pixels: []u8, ok: bool) {
    images := &container_of(app.ctx, State, "ctx").images
    names := [2]string{fmt.tprintf("picture %s 0", key), fmt.tprintf("picture %s 1", key)}
    rooms: [2]Image
    fits: [2]bool
    for name, index in names {
        rooms[index], fits[index] = images.icons[name]
        fits[index] = fits[index] && rooms[index].width == width && rooms[index].height == height
    }
    older := 0 if !fits[0] || (fits[1] && rooms[0].sequence < rooms[1].sequence) else 1
    if fits[older] {
        images.sequence += 1
        image = rooms[older]
        image.sequence = images.sequence
        images.icons[names[older]] = image
        return image, screen_pixels(app.screen, image), true
    }
    words: []u32
    image, words, ok = image_store(images, app.screen, width, height)
    if !ok {
        return
    }
    if name := names[older]; name in images.icons {
        images.icons[name] = image
    } else {
        images.icons[strings.clone(name)] = image
    }
    return image, slice.to_bytes(words), true
}

// The newer of key's frames from picture_next_frame, while it is still stored at width × height.
picture_last_frame :: proc(app: ^App, key: string, width, height: int) -> (image: Image, found: bool) {
    images := &container_of(app.ctx, State, "ctx").images
    for index in 0 ..< 2 {
        name := fmt.tprintf("picture %s %d", key, index)
        room, stored := images.icons[name]
        if stored && room.width == width && room.height == height && (!found || room.sequence > image.sequence) {
            image, found = room, true
        }
    }
    return
}

// Draws it over rect this frame, scaled by the host to fit.
picture_draw :: proc(app: ^App, rect: mu.Rect, image: Image) {
    images := &container_of(app.ctx, State, "ctx").images
    append(&images.drawn, image)
    mu.draw_image(app.ctx, rect, u32(len(images.drawn) - 1))
}

// A stored image's own bytes in sc2's pixel area.
screen_pixels :: proc(screen: ^sc2.Screen, image: Image) -> []u8 {
    return screen.pixels[image.offset:][:image.width * image.height * 4]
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

// A cut corner is see-through.
box_paint :: proc(pixels: []u32, key: Image_Key) {
    width, height := i32(key.width), i32(key.height)
    for row in 0 ..< height {
        for column in 0 ..< width {
            color: u32
            shown := shapes.box_pixel(key.box, width, height, i32(key.line), column, row, &color)
            pixels[row * width + column] = shown ? pixel(color) : 0
        }
    }
}

// The glyph over the box, blended in by coverage; glyph.c places it inside the border.
glyph_paint :: proc(pixels: []u32, key: Image_Key, font: Host_Font) {
    coverage := make([]u8, key.width * key.height, context.temp_allocator)
    drawn: bool
    if font.kind == sc2.FONT_BUILT_IN {
        drawn = sc2ui_glyph_built_in(u32(key.glyph), i32(key.width), i32(key.height), i32(key.line), raw_data(coverage))
    } else {
        // (hole cstring-buffer) font path cloned to a temp cstring per glyph paint; a stack [PATH_CAPACITY]u8.
        path := strings.clone_to_cstring(font.path, context.temp_allocator)
        drawn = sc2ui_glyph(path, u32(key.glyph), i32(key.width), i32(key.height), i32(key.line), raw_data(coverage))
    }
    if !drawn {
        return
    }
    for &target, index in pixels {
        target = pixel(shapes.mix(pixel(target), key.ink, i32(coverage[index]), 255))
    }
}

// A button's box over rect in color, its border leaning toward text, with nothing on it; what the app
// draws after lies on it.
button_draw :: proc(app: ^App, rect: mu.Rect, color, text: u32) {
    box(container_of(app.ctx, State, "ctx"), rect, shapes.button(color, text))
}

// look over rect with glyph on it in ink, as glyph_button draws it, without the click.
glyph_box :: proc(app: ^App, rect: mu.Rect, look: Box, glyph: rune, ink: u32) {
    box(container_of(app.ctx, State, "ctx"), rect, look, glyph, ink)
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

// A button as wide as its layout gives it, its text in cells over the box from the left, or in
// its middle when centered.
text_button :: proc(app: ^App, text: string, lit := false, selected := false, centered := false) -> (result: mu.Result_Set) {
    id := mu.get_id(app.ctx, text)
    rect: mu.Rect
    look: Box
    ink: mu.Color
    result, rect, look, ink = button_control(app.ctx, id, lit, selected)
    box(container_of(app.ctx, State, "ctx"), rect, look)
    left := centered ? rect.x + (rect.w - text_width(nil, text)) / 2 : rect.x + 1
    mu.draw_text(app.ctx, nil, text, {left, rect.y}, ink)
    return
}

// Text as text, as wide as its layout gives it; under the mouse it shows as a button.
plain_button :: proc(app: ^App, text: string) -> (result: mu.Result_Set) {
    ctx := app.ctx
    id := mu.get_id(ctx, text)
    rect: mu.Rect
    look: Box
    ink: mu.Color
    result, rect, look, ink = button_control(ctx, id, false, false)
    if ctx.hover_id == id || ctx.focus_id == id {
        box(container_of(ctx, State, "ctx"), rect, look)
    }
    mu.draw_text(ctx, nil, text, {rect.x, rect.y}, ink)
    return
}

// What the buttons share: the click, and the shade. Lit is inverted: the text color fills it and
// the label takes the window's.
@(private = "file")
button_control :: proc(ctx: ^mu.Context, id: mu.Id, lit, selected: bool) -> (result: mu.Result_Set, rect: mu.Rect, look: Box, ink: mu.Color) {
    rect = mu.layout_next(ctx)
    mu.update_control(ctx, id, rect)
    if ctx.mouse_pressed_bits == {.LEFT} && ctx.focus_id == id {
        result += {.SUBMIT}
    }
    colorid := ctx.focus_id == id ? mu.Color_Type.BUTTON_FOCUS : ctx.hover_id == id || selected ? .BUTTON_HOVER : .BUTTON
    color, text := color_word(ctx.style.colors[colorid]), color_word(ctx.style.colors[.TEXT])
    look, ink = shapes.button(color, text), ctx.style.colors[.TEXT]
    if lit {
        look = shapes.lit(color, text)
        ink = ctx.style.colors[.WINDOW_BG]
    }
    return
}

// microui draws every control's background here: buttons and inputs become boxes.
draw_frame :: proc(ctx: ^mu.Context, rect: mu.Rect, colorid: mu.Color_Type) {
    state := container_of(ctx, State, "ctx")
    color := color_word(ctx.style.colors[colorid])
    text := color_word(ctx.style.colors[.TEXT])
    window := color_word(ctx.style.colors[.WINDOW_BG])
    #partial switch colorid {
    case .BUTTON, .BUTTON_HOVER, .BUTTON_FOCUS:
        box(state, rect, shapes.button(color, text))
    case .BASE, .BASE_HOVER, .BASE_FOCUS:
        box(state, rect, shapes.field(color, text, window))
    case:
        mu.draw_rect(ctx, rect, ctx.style.colors[colorid])
    }
}

// 0xRRGGBBAA to sc2's pixel: R, G, B, A in memory.
pixel :: proc(color: u32) -> u32 {
    return bits.byte_swap(color)
}
