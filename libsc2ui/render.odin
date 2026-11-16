package ui

import "core:unicode/utf8"
import mu "../vendor/microui"
import uni "../vendor/uni"
import "sc2"

// One sc2 cell node before it becomes cells: the window, or one microui container body. A body
// scrolled part of a cell shows one more row or column, which the host moves by the eighths.
Layer :: struct {
    shown:         mu.Rect,  // screen cells the node shows
    eighths:       mu.Vec2,  // the part of the scroll the layout could not show in whole cells
    parent:        int,      // index in Picture.layers; -1 for the window
    columns, rows: int,      // the grid: shown plus the partly scrolled row or column
    glyphs:        []rune,   // the grid's slices are temporary and end with the tick
    foregrounds:   []u32,
    backgrounds:   []u32,
    wide:          []bool,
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

render :: proc(picture: ^Picture, ctx: ^mu.Context, screen: ^sc2.Screen) {
    clear(&picture.layers)
    open := make([dynamic]int, context.temp_allocator)  // the layers being drawn into, innermost last
    append(&open, layer_open(picture, {0, 0, i32(screen.columns), i32(screen.rows)}, {}, -1))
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
        case ^mu.Command_Rect:
            fill(layer, rect_intersect(variant.rect, clip), color_word(variant.color))
        case ^mu.Command_Text:
            write(layer, variant.pos, variant.str, color_word(variant.color), clip)
        case ^mu.Command_Icon:
            centre := mu.Vec2{variant.rect.x + (variant.rect.w - 1) / 2, variant.rect.y + (variant.rect.h - 1) / 2}
            glyph, length := utf8.encode_rune(ICON_GLYPHS[variant.id])
            write(layer, centre, string(glyph[:length]), color_word(variant.color), clip)
        case ^mu.Command_Jump:
        }
    }
    cells_commit(picture, screen)
}

layer_open :: proc(picture: ^Picture, shown: mu.Rect, eighths: mu.Vec2, parent: int) -> int {
    columns := int(shown.w) + (eighths.x != 0 ? 1 : 0)
    rows := int(shown.h) + (eighths.y != 0 ? 1 : 0)
    count := columns * rows
    layer := Layer {
        shown = shown, eighths = eighths, parent = parent, columns = columns, rows = rows,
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

// A rect covers what was under it; one with alpha 0 changes nothing.
fill :: proc(layer: ^Layer, rect: mu.Rect, color: u32) {
    if color & 0xff == 0 {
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

// Node 0 is an empty root; layer n is node n + 1, placed in its parent's grid.
cells_commit :: proc(picture: ^Picture, screen: ^sc2.Screen) {
    clear(&picture.styles)
    screen.nodes = {}
    screen.nodes[0] = {kind = sc2.NODE_EMPTY, columns = screen.columns, rows = screen.rows,
                       content_width = screen.columns, content_height = screen.rows}
    storage := 0
    for &layer, index in picture.layers[:min(len(picture.layers), len(screen.nodes) - 1)] {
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
        origin := layer.parent < 0 ? mu.Vec2{} : mu.Vec2{picture.layers[layer.parent].shown.x, picture.layers[layer.parent].shown.y}
        screen.nodes[index + 1] = {
            kind = sc2.NODE_CELLS, parent = u8(layer.parent + 1), storage_offset = u32(storage),
            column = i16(layer.shown.x - origin.x), row = i16(layer.shown.y - origin.y),
            columns = u16(layer.shown.w), rows = u16(layer.shown.h),
            content_width = u16(layer.columns), content_height = u16(layer.rows),
            scroll_column = u8(layer.eighths.x), scroll_row = u8(layer.eighths.y),
        }
        storage += len(layer.glyphs)
    }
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
