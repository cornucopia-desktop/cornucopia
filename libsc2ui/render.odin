package ui

import "core:unicode/utf8"
import mu "../vendor/microui"
import uni "../vendor/uni"
import "sc2"

// The window, or one microui container body. It becomes an empty frame node that places, clips
// and scrolls it, then its images, then its cells on top. A body scrolled part of a cell shows
// one more row or column, which the host moves by the eighths.
Layer :: struct {
    shown:         mu.Rect,  // screen cells the frame shows
    eighths:       mu.Vec2,  // the part of the scroll the layout could not show in whole cells
    parent:        int,      // index in Picture.layers; -1 for the window
    frame:         int,      // its frame node, once committed; node 0 for the window
    images:        [dynamic]Placed,
    columns, rows: int,      // the grid: shown plus the partly scrolled row or column
    glyphs:        []rune,   // the grid's slices are temporary and end with the tick
    foregrounds:   []u32,
    backgrounds:   []u32,
    wide:          []bool,
}

Placed :: struct {
    rect:  mu.Rect,  // screen cells
    image: Image,
}

// The last frame's layers, kept for the next tick's mouse.
Picture :: struct {
    layers: [dynamic]Layer,
    styles: map[[2]u32]u16,  // foreground and background to sc2 style, rebuilt each frame
}

ICON_GLYPHS := [mu.Icon]rune {
    .NONE      = ' ',
    .CLOSE     = '×',
    .CHECK     = '✓',
    .COLLAPSED = '▸',
    .EXPANDED  = '▾',
    .RESIZE    = '◢',
}

text_width :: proc(font: mu.Font, text: string) -> i32 {
    width: i32
    for character in text {
        width += i32(max(uni.rune_width(character), 0))
    }
    return width
}

text_height :: proc(font: mu.Font) -> i32 {
    return 1
}

render :: proc(picture: ^Picture, ctx: ^mu.Context, screen: ^sc2.Screen, images: ^Images) {
    clear(&picture.layers)
    open := make([dynamic]int, context.temp_allocator)  // the layers being drawn into, innermost last
    // A column and a row past the screen, which sc2 cuts at the window's edge: they cover the
    // pixels short of a whole cell, where the host's own background would show.
    append(&open, layer_open(picture, {0, 0, i32(screen.columns) + 1, i32(screen.rows) + 1}, {}, -1))
    clip := mu.Rect{0, 0, i32(screen.columns), i32(screen.rows)}
    command: ^mu.Command
    for mu.next_command(ctx, &command) {
        layer := &picture.layers[open[len(open) - 1]]
        switch variant in command.variant {
        case ^mu.Command_Layer:
            append(&open, layer_open(picture, variant.rect, variant.scroll, open[len(open) - 1]))
        case ^mu.Command_Layer_End:
            pop(&open)
        case ^mu.Command_Clip:
            clip = variant.rect
        case ^mu.Command_Image:
            append(&layer.images, Placed{variant.rect, images.drawn[variant.id]})
            fill(layer, variant.rect, 0, true)
        case ^mu.Command_Rect:
            fill(layer, rect_intersect(variant.rect, clip), color_word(variant.color), false)
        case ^mu.Command_Text:
            write(layer, variant.pos, variant.str, color_word(variant.color), clip)
        case ^mu.Command_Icon:
            centre := mu.Vec2{variant.rect.x + (variant.rect.w - 1) / 2, variant.rect.y + (variant.rect.h - 1) / 2}
            glyph, length := utf8.encode_rune(ICON_GLYPHS[variant.id])
            write(layer, centre, string(glyph[:length]), color_word(variant.color), clip)
        case ^mu.Command_Jump:
        }
    }
    edges_pad(picture)
    cells_commit(picture, screen)
}

// The padding column and row take what shows in the cell beside them, with no glyph.
edges_pad :: proc(picture: ^Picture) {
    root := &picture.layers[0]
    if root.columns < 2 || root.rows < 2 {
        return
    }
    last_column, last_row := root.columns - 1, root.rows - 1
    for row in 0 ..< root.rows {
        beside := shown_background(picture, i32(last_column - 1), i32(min(row, last_row - 1)))
        root.backgrounds[row * root.columns + last_column] = beside
    }
    for column in 0 ..< last_column {
        root.backgrounds[last_row * root.columns + column] = shown_background(picture, i32(column), i32(last_row - 1))
    }
}

// The background of the topmost layer with an opaque one at the screen cell; 0 when none has.
shown_background :: proc(picture: ^Picture, column, row: i32) -> u32 {
    #reverse for &layer in picture.layers {
        x, y := column - layer.shown.x, row - layer.shown.y
        if x < 0 || y < 0 || x >= i32(layer.columns) || y >= i32(layer.rows) {
            continue
        }
        if background := layer.backgrounds[int(y) * layer.columns + int(x)]; background & 0xff != 0 {
            return background
        }
    }
    return 0
}

layer_open :: proc(picture: ^Picture, shown: mu.Rect, eighths: mu.Vec2, parent: int) -> int {
    columns := int(shown.w) + (eighths.x != 0 ? 1 : 0)
    rows := int(shown.h) + (eighths.y != 0 ? 1 : 0)
    count := columns * rows
    layer := Layer {
        shown = shown, eighths = eighths, parent = parent, columns = columns, rows = rows,
        images = make([dynamic]Placed, context.temp_allocator),
        glyphs = make([]rune, count, context.temp_allocator),
        foregrounds = make([]u32, count, context.temp_allocator),
        backgrounds = make([]u32, count, context.temp_allocator),
        wide = make([]bool, count, context.temp_allocator),
    }
    for &glyph in layer.glyphs {
        glyph = ' '
    }
    append(&picture.layers, layer)
    return len(picture.layers) - 1
}

// The part of rect, in screen cells, that lands in the layer's grid, in grid cells.
grid_rect :: proc(layer: ^Layer, rect: mu.Rect) -> mu.Rect {
    moved := mu.Rect{rect.x - layer.shown.x, rect.y - layer.shown.y, rect.w, rect.h}
    return rect_intersect(moved, {0, 0, i32(layer.columns), i32(layer.rows)})
}

// A rect covers what was under it; one with alpha 0 changes nothing, unless it clears the cells
// over an image so the image shows.
fill :: proc(layer: ^Layer, rect: mu.Rect, color: u32, clearing: bool) {
    if color & 0xff == 0 && !clearing {
        return
    }
    area := grid_rect(layer, rect)
    for row in area.y ..< area.y + area.h {
        for column in area.x ..< area.x + area.w {
            index := int(row) * layer.columns + int(column)
            layer.glyphs[index] = ' '
            layer.wide[index] = false
            layer.backgrounds[index] = color
        }
    }
}

// Text keeps the background under it. A wide glyph takes its cell and the next; one cut by the
// clip is dropped, and combining marks are dropped, since a cell holds one codepoint.
write :: proc(layer: ^Layer, position: mu.Vec2, text: string, color: u32, clip: mu.Rect) {
    area := grid_rect(layer, clip)
    row := position.y - layer.shown.y
    if row < area.y || row >= area.y + area.h {
        return
    }
    column := position.x - layer.shown.x
    for character in text {
        width := i32(uni.rune_width(character))
        if width <= 0 {
            continue
        }
        if column >= area.x && column + width <= area.x + area.w {
            index := int(row) * layer.columns + int(column)
            layer.glyphs[index] = character
            layer.foregrounds[index] = color
            layer.wide[index] = width == 2
            if width == 2 {
                layer.glyphs[index + 1] = ' '
            }
        }
        column += width
    }
}

// Node 0 is the window and the window layer's frame. Each layer after it takes a frame node in
// its parent's frame, then its images, then its cells, so cells draw over the images under them.
cells_commit :: proc(picture: ^Picture, screen: ^sc2.Screen) {
    clear(&picture.styles)
    screen.nodes = {}
    screen.nodes[0] = {kind = sc2.NODE_EMPTY, columns = screen.columns, rows = screen.rows,
                       content_width = screen.columns, content_height = screen.rows}
    next, storage := 1, 0
    for &layer in picture.layers {
        if layer.parent < 0 {
            layer.frame = 0
        } else {
            parent := &picture.layers[layer.parent]
            if !node_place(screen, &next, {
                kind = sc2.NODE_EMPTY, parent = u8(parent.frame),
                column = i16(layer.shown.x - parent.shown.x), row = i16(layer.shown.y - parent.shown.y),
                columns = u16(layer.shown.w), rows = u16(layer.shown.h),
                content_width = u16(layer.shown.w), content_height = u16(layer.shown.h),
                scroll_column = u8(layer.eighths.x), scroll_row = u8(layer.eighths.y),
            }) {
                return
            }
            layer.frame = next - 1
        }
        for placed in layer.images {
            image := placed.image
            if !node_place(screen, &next, {
                kind = sc2.NODE_PIXELS, parent = u8(layer.frame), storage_offset = u32(image.offset),
                sequence = image.sequence,
                column = i16(placed.rect.x - layer.shown.x), row = i16(placed.rect.y - layer.shown.y),
                columns = u16(placed.rect.w), rows = u16(placed.rect.h),
                content_width = u16(image.width), content_height = u16(image.height),
            }) {
                return
            }
        }
        for glyph, cell in layer.glyphs {
            pair := [2]u32{layer.foregrounds[cell], layer.backgrounds[cell]}
            style, known := picture.styles[pair]
            if !known && len(picture.styles) < sc2.STYLE_CAPACITY {
                style = u16(len(picture.styles))
                picture.styles[pair] = style
                screen.styles[style] = {foreground = pair[0], background = pair[1]}
            }
            screen.cells[storage + cell] = sc2.cell(glyph, style, layer.wide[cell])
        }
        if !node_place(screen, &next, {
            kind = sc2.NODE_CELLS, parent = u8(layer.frame), storage_offset = u32(storage),
            columns = u16(layer.columns), rows = u16(layer.rows),
            content_width = u16(layer.columns), content_height = u16(layer.rows),
        }) {
            return
        }
        storage += len(layer.glyphs)
    }
}

// False once sc2's nodes run out; what is left is not drawn.
node_place :: proc(screen: ^sc2.Screen, next: ^int, node: sc2.Node) -> bool {
    if next^ >= len(screen.nodes) {
        return false
    }
    screen.nodes[next^] = node
    next^ += 1
    return true
}

rect_intersect :: proc(first, second: mu.Rect) -> mu.Rect {
    left, top := max(first.x, second.x), max(first.y, second.y)
    right := min(first.x + first.w, second.x + second.w)
    bottom := min(first.y + first.h, second.y + second.h)
    return {left, top, max(right - left, 0), max(bottom - top, 0)}
}

color_word :: proc(color: mu.Color) -> u32 {
    return u32(color.r) << 24 | u32(color.g) << 16 | u32(color.b) << 8 | u32(color.a)
}
