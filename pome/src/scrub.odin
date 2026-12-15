// The links among the drawn rows, in screen cells: ctrl+alt+arrows light one, enter follows one.
package pome

import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:helix"
import "pear:text"
import "links"

// The shown text's rows drawn in body into the found links.
links_scan :: proc(pome: ^Pome, shown: ^text.Text, body: mu.Rect) {
    pome.body = body
    for row in 0 ..< int(body.h) {
        line := shown.top_line + row
        if line >= helix.line_count(shown.document) {
            break
        }
        runes := text.line_runes(shown.document, line)
        links_add(pome, {int(body.y) + row, int(body.x)}, runes, text.cell_starts(runes), shown.left_cell)
    }
}

// One row's links, drawn from cell left at origin.
links_add :: proc(pome: ^Pome, origin: links.Cell, runes: []rune, starts: []int, left: int) {
    first := pome.found.count
    links.scan(&pome.found, origin.row, runes, starts, left)
    for &link in pome.found.links[first:pome.found.count] {
        link.at.cell += origin.cell
    }
}

// Every link blue and underlined, the lit one over the selection's color, once every row is
// scanned.
links_draw :: proc(pome: ^Pome) {
    ctx := pome.ctx
    blue := ui.color(ui.palette(pome)[0xD])  // base0D
    for &link in pome.found.links[:pome.found.count] {
        link_draw(pome, &link, blue)
    }
    link, lit := link_lit(pome)
    if !lit {
        pome.lit = nil
        return
    }
    mu.draw_rect(ctx, {i32(link.at.cell), i32(link.at.row), i32(link.cells), 1}, ctx.style.colors[.SELECTION_BG])
    link_draw(pome, link, ctx.style.colors[.TEXT])
}

// Its drawn cells' text again, underlined in color; a link scrolled partly off the left keeps
// only what shows.
@(private = "file")
link_draw :: proc(pome: ^Pome, link: ^links.Link, color: mu.Color) {
    shown := links.target(link)
    for utf8.rune_count(shown) > link.cells {
        _, size := utf8.decode_rune(shown)
        shown = shown[size:]
    }
    mu.draw_text(pome.ctx, ui.face_font({.Underline}), shown, {i32(link.at.cell), i32(link.at.row)}, color)
}

// The link nearest the lit one, else the caret, lit; false when none is that way.
link_light :: proc(pome: ^Pome, direction: links.Direction) -> bool {
    from, is_lit := pome.lit.?
    if !is_lit {
        from = caret_cell(pome)
    }
    index := links.nearest(&pome.found, from, direction) or_return
    pome.lit = pome.found.links[index].at
    return true
}

link_lit :: proc(pome: ^Pome) -> (link: ^links.Link, ok: bool) {
    lit := pome.lit.? or_return
    index := links.under(&pome.found, lit) or_return
    return &pome.found.links[index], true
}

link_at_caret :: proc(pome: ^Pome) -> (link: ^links.Link, ok: bool) {
    index := links.under(&pome.found, caret_cell(pome)) or_return
    return &pome.found.links[index], true
}

// The area's top left while it shows no text.
@(private = "file")
caret_cell :: proc(pome: ^Pome) -> links.Cell {
    shown, has_text := area_text(pome)
    if !has_text {
        return {}
    }
    caret := text.caret(shown)
    return {int(pome.body.y) + caret.line - shown.top_line, int(pome.body.x) + text.cell_of(shown.document, caret) - shown.left_cell}
}
