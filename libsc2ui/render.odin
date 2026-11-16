package ui

import "core:unicode/utf8"
import mu "../vendor/microui"
import uni "../vendor/uni"
import "sc2"

// One frame before it becomes sc2 cells: a glyph and two RGBA colors per cell.
Grid :: struct {
    columns, rows: int,
    glyphs:        []rune,
    foregrounds:   []u32,
    backgrounds:   []u32,
    wide:          []bool,
    styles:        map[[2]u32]u16,  // foreground and background to sc2 style, rebuilt each frame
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

render :: proc(grid: ^Grid, ctx: ^mu.Context, screen: ^sc2.Screen) {
    grid_size(grid, int(screen.columns), int(screen.rows))
    window := mu.Rect{0, 0, i32(grid.columns), i32(grid.rows)}
    clip := window
    command: ^mu.Command
    for mu.next_command(ctx, &command) {
        switch variant in command.variant {
        case ^mu.Command_Clip:
            clip = rect_intersect(variant.rect, window)
        case ^mu.Command_Rect:
            fill(grid, rect_intersect(variant.rect, clip), color_word(variant.color))
        case ^mu.Command_Text:
            write(grid, variant.pos, variant.str, color_word(variant.color), clip)
        case ^mu.Command_Icon:
            centre := mu.Vec2{variant.rect.x + (variant.rect.w - 1) / 2, variant.rect.y + (variant.rect.h - 1) / 2}
            glyph, length := utf8.encode_rune(ICON_GLYPHS[variant.id])
            write(grid, centre, string(glyph[:length]), color_word(variant.color), clip)
        case ^mu.Command_Jump:
        }
    }
    cells_commit(grid, screen)
}

grid_size :: proc(grid: ^Grid, columns, rows: int) {
    if grid.columns != columns || grid.rows != rows {
        delete(grid.glyphs)
        delete(grid.foregrounds)
        delete(grid.backgrounds)
        delete(grid.wide)
        grid.columns, grid.rows = columns, rows
        grid.glyphs = make([]rune, columns * rows)
        grid.foregrounds = make([]u32, columns * rows)
        grid.backgrounds = make([]u32, columns * rows)
        grid.wide = make([]bool, columns * rows)
    }
    for index in 0 ..< columns * rows {
        grid.glyphs[index] = ' '
        grid.wide[index] = false
    }
}

// A rect covers what was under it; one with alpha 0 changes nothing.
fill :: proc(grid: ^Grid, rect: mu.Rect, color: u32) {
    if color & 0xff == 0 {
        return
    }
    for row in rect.y ..< rect.y + rect.h {
        for column in rect.x ..< rect.x + rect.w {
            index := int(row) * grid.columns + int(column)
            grid.glyphs[index] = ' '
            grid.wide[index] = false
            grid.backgrounds[index] = color
        }
    }
}

// Text keeps the background under it. A wide glyph takes its cell and the next; one cut by the
// clip is dropped, and combining marks are dropped, since a cell holds one codepoint.
write :: proc(grid: ^Grid, position: mu.Vec2, text: string, color: u32, clip: mu.Rect) {
    row := position.y
    if row < clip.y || row >= clip.y + clip.h {
        return
    }
    column := position.x
    for character in text {
        width := i32(uni.rune_width(character))
        if width <= 0 {
            continue
        }
        if column >= clip.x && column + width <= clip.x + clip.w {
            index := int(row) * grid.columns + int(column)
            grid.glyphs[index] = character
            grid.foregrounds[index] = color
            grid.wide[index] = width == 2
            if width == 2 {
                grid.glyphs[index + 1] = ' '
            }
        }
        column += width
    }
}

cells_commit :: proc(grid: ^Grid, screen: ^sc2.Screen) {
    clear(&grid.styles)
    for index in 0 ..< grid.columns * grid.rows {
        pair := [2]u32{grid.foregrounds[index], grid.backgrounds[index]}
        style, known := grid.styles[pair]
        if !known && len(grid.styles) < sc2.STYLE_CAPACITY {
            style = u16(len(grid.styles))
            grid.styles[pair] = style
            screen.styles[style] = {foreground = pair[0], background = pair[1]}
        }
        screen.cells[index] = sc2.cell(grid.glyphs[index], style, grid.wide[index])
    }
    columns, rows := u16(grid.columns), u16(grid.rows)
    screen.nodes = {}
    screen.nodes[0] = {kind = sc2.NODE_EMPTY, columns = columns, rows = rows, content_width = columns, content_height = rows}
    screen.nodes[1] = {kind = sc2.NODE_CELLS, parent = 0, columns = columns, rows = rows,
                       content_width = columns, content_height = rows}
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
