// The links among the drawn rows, in screen cells: ctrl+alt+arrows light one, enter follows one.
package pome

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

// The lit link drawn over, once every row is scanned.
link_lit_draw :: proc(pome: ^Pome) {
    link, lit := link_lit(pome)
    if !lit {
        pome.lit = nil
        return
    }
    ctx := pome.ctx
    at := mu.Vec2{i32(link.at.cell), i32(link.at.row)}
    mu.draw_rect(ctx, {at.x, at.y, i32(link.cells), 1}, ctx.style.colors[.SELECTION_BG])
    mu.draw_text(ctx, nil, links.target(link), at, ctx.style.colors[.TEXT])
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
