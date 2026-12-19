// What its servers say of the name the mouse rests on, in a box over its line, asked for once the
// mouse rests (the worker's pause). The mouse leaving the char, a click, or a caret moved or text
// changed by anything closes it.
package text

import "core:strings"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../helix"

HOVER_ROWS :: 12  // at most
HOVER_COLUMNS :: 80  // at most

// Asked of the char at; said once it came. Closed by a caret move, at stays so the same char does
// not ask again until the mouse leaves it.
Hover :: struct {
    at:   int,
    said: Maybe(string),
}

// Before the caret's move is forgotten: a char under the mouse asks once; leaving it closes.
@(private)
hover_follow :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) {
    servers, served := text.servers.?
    if !served || !text.hovering {
        return
    }
    ctx := app.ctx
    at, over := char_at(text, body, ctx.mouse_pos)
    over = over && mu.mouse_over(ctx, body) && !text.dragging && ctx.mouse_pressed_bits == {}
    held, has := &text.hover.?
    if !has || !over || held.at != at {
        hover_close(text)
        if over {
            helix.language_servers_hover(servers, text.document, at)
            text.hover = Hover{at = at}
        }
        return
    }
    if text.moved {
        said_forget(held)
        helix.language_servers_hover_close(servers)
        return
    }
    if _, came := held.said.?; came {
        return
    }
    if said, arrived := helix.language_servers_hover_take(servers); arrived {
        held.said = said
    }
}

hover_close :: proc(text: ^Text) {
    held, has := &text.hover.?
    if !has {
        return
    }
    said_forget(held)
    if servers, served := text.servers.?; served {
        helix.language_servers_hover_close(servers)
    }
    text.hover = nil
}

// Above the hovered char's line, else below it, its lines wrapped to the box.
@(private)
hover_draw :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) {
    held, has := text.hover.?
    if !has {
        return
    }
    said, came := held.said.?
    if !came {
        return
    }
    lines := wrap(said, min(HOVER_COLUMNS, int(body.w)))
    rows := min(len(lines), HOVER_ROWS)
    width := 1
    for line in lines[:rows] {
        width = max(width, utf8.rune_count(line))
    }
    hovered := position_of(text.document, held.at)
    line_y := body.y + i32(hovered.line - text.top_line)
    above := line_y - i32(rows) - 1  // its shadow's row between it and the line
    x := clamp(body.x + i32(cell_of(text.document, hovered) - text.left_cell), body.x, body.x + body.w - i32(width))
    y := above >= body.y ? above : line_y + 1
    box := mu.Rect{x, y, i32(width), i32(rows)}
    ui.overlay_begin(app, "text hover", box, .Below)
    for line, row in lines[:rows] {
        mu.draw_text(app.ctx, nil, line, {box.x, box.y + i32(row)}, app.ctx.style.colors[.TEXT])
    }
    ui.overlay_end(app)
}

@(private = "file")
said_forget :: proc(held: ^Hover) {
    if said, came := held.said.?; came {
        delete(said)
    }
    held.said = nil
}

// The char drawn under mouse, when one is: not past a line's end or the text's.
@(private = "file")
char_at :: proc(text: ^Text, body: mu.Rect, mouse: mu.Vec2) -> (at: int, ok: bool) {
    line := text.top_line + int(mouse.y - body.y)
    cell := text.left_cell + int(mouse.x - body.x)
    if line < 0 || line >= helix.line_count(text.document) || cell < 0 {
        return
    }
    runes := line_runes(text.document, line, cell + 1)
    column := column_at(runes, cell)
    if column >= len(runes) {
        return
    }
    return char_of(text.document, {line, column}), true
}

// Each line of said cut into lines of at most width chars, at a space when one is. Temp-allocated.
@(private = "file")
wrap :: proc(said: string, width: int) -> []string {
    wrapped := make([dynamic]string, context.temp_allocator)
    for line in strings.split_lines(said, context.temp_allocator) {
        rest := utf8.string_to_runes(line, context.temp_allocator)
        for len(rest) > width {
            cut := width
            for index := width; index > 0; index -= 1 {
                if rest[index] == ' ' {
                    cut = index
                    break
                }
            }
            append(&wrapped, utf8.runes_to_string(rest[:cut], context.temp_allocator))
            rest = rest[cut:]
            for len(rest) > 0 && rest[0] == ' ' {
                rest = rest[1:]
            }
        }
        append(&wrapped, utf8.runes_to_string(rest, context.temp_allocator))
    }
    return wrapped[:]
}
