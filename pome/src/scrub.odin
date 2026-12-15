// The links among the shown text's drawn rows: ctrl+alt+arrows light one, enter follows one.
package pome

import mu "../../vendor/microui"
import "pear:helix"
import "pear:text"
import "links"

// The rows drawn in body into the found links, the lit one drawn over.
links_scan :: proc(pome: ^Pome, shown: ^text.Text, body: mu.Rect) {
    links.clear(&pome.found)
    for row in 0 ..< int(body.h) {
        line := shown.top_line + row
        if line >= helix.line_count(shown.document) {
            break
        }
        runes := text.line_runes(shown.document, line)
        links.scan(&pome.found, row, runes, text.cell_starts(runes), shown.left_cell)
    }
    lit, is_lit := pome.lit.?
    if !is_lit {
        return
    }
    index, still := links.under(&pome.found, lit)
    if !still {
        pome.lit = nil
        return
    }
    link := &pome.found.links[index]
    ctx := pome.ctx
    at := mu.Vec2{body.x + i32(link.at.cell), body.y + i32(link.at.row)}
    mu.draw_rect(ctx, {at.x, at.y, i32(link.cells), 1}, ctx.style.colors[.SELECTION_BG])
    mu.draw_text(ctx, nil, links.target(link), at, ctx.style.colors[.TEXT])
}

// The link nearest the lit one, else the caret, lit; false when none is that way.
link_light :: proc(pome: ^Pome, direction: links.Direction) -> bool {
    from, is_lit := pome.lit.?
    if !is_lit {
        from = caret_cell(document_shown(pome))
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
    index := links.under(&pome.found, caret_cell(document_shown(pome))) or_return
    return &pome.found.links[index], true
}

@(private = "file")
caret_cell :: proc(shown: ^text.Text) -> links.Cell {
    caret := text.caret(shown)
    return {caret.line - shown.top_line, text.cell_of(shown.document, caret) - shown.left_cell}
}
