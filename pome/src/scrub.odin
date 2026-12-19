// The links among the drawn rows, in screen cells: alt+arrows light one, alt+enter follows it.
// While the command line is typed in, only the pane's are lit; else only the shown view's.
package pome

import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:helix"
import "pear:host"
import "pear:text"
import "links"

ARROWS := [links.Direction]ui.Navigation {
    .Left  = .LEFT,
    .Right = .RIGHT,
    .Up    = .UP,
    .Down  = .DOWN,
}

// alt alone held: the arrows light the nearest link that way, enter follows the lit one. Lifting
// alt drops it.
links_take :: proc(pome: ^Pome) {
    if pome.ctx.key_down_bits & {.ALT, .SHIFT, .CTRL} != {.ALT} {
        pome.lit = nil
        return
    }
    presses := ui.navigation_presses(pome)
    for key, direction in ARROWS {
        for _ in 0 ..< presses[key] {
            link_light(pome, direction)
        }
        ui.navigation_take(pome, key)
    }
    if _, lit := link_lit(pome); lit && presses[.ENTER] > 0 {
        ui.navigation_take(pome, .ENTER)
        host.line_start(pome, "follow_link")
    }
}

// What the found links were scanned from; the terminal's cells are kept beside it.
Links_Scanned :: struct {
    area, pane:          mu.Rect,
    view:                View,
    document:            ^helix.Document,  // nil when no text was drawn
    revision:            u64,
    top_line, left_cell: int,
    run, run_top, run_length: int,
}

// The links in the rows just drawn, shown's when a text was, scanned again only when those rows
// change.
links_follow :: proc(pome: ^Pome, shown: Maybe(^text.Text)) {
    pane := &pome.pane
    now := Links_Scanned{area = pome.area, pane = pane.rect, view = pome.view}
    if drawn, has_text := shown.?; has_text {
        pome.body = text.body_of(drawn, pome.area)
        now.document, now.revision = drawn.document, helix.revision(drawn.document)
        now.top_line, now.left_cell = drawn.top_line, drawn.left_cell
    }
    if pane.rect != {} && pane.count > 0 {
        run := &pane.runs[pane.shown]
        now.run, now.run_top, now.run_length = pane.dropped + pane.shown, run.top, strings.builder_len(run.output)
    }
    cells := pome.view == .Terminal ? pome.terminal.shell.cells : nil
    if now == pome.scanned && slice.equal(cells, pome.scanned_cells[:]) {
        return
    }
    pome.scanned = now
    clear(&pome.scanned_cells)
    append(&pome.scanned_cells, ..cells)
    links.clear(&pome.found)
    if drawn, has_text := shown.?; has_text {
        text_links_scan(pome, drawn)
    } else if pome.view == .Terminal {
        terminal_links_scan(pome)
    }
    pane_links_scan(pome)
}

// The text's rows drawn in the body into the found links.
@(private = "file")
text_links_scan :: proc(pome: ^Pome, shown: ^text.Text) {
    body := pome.body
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
    hidden := utf8.rune_count(shown) - link.cells
    for _ in 0 ..< hidden {
        _, size := utf8.decode_rune(shown)
        shown = shown[size:]
    }
    mu.draw_text(pome.ctx, ui.face_font({.Underline}), shown, {i32(link.at.cell), i32(link.at.row)}, color)
}

// The shell's rows drawn in the area into the found links.
@(private = "file")
terminal_links_scan :: proc(pome: ^Pome) {
    area := pome.area
    shell := &pome.terminal.shell
    columns := int(shell.columns)
    for row in 0 ..< min(int(shell.rows), int(area.h)) {
        if len(shell.cells) < (row + 1) * columns {
            break
        }
        runes := make([dynamic]rune, context.temp_allocator)
        starts := make([dynamic]int, context.temp_allocator)
        for cell, column in shell.cells[row * columns:][:columns] {
            if cell.flags & libterminal.SPACER == 0 {
                append(&runes, cell.codepoint == 0 ? ' ' : cell.codepoint)
                append(&starts, column)
            }
        }
        append(&starts, columns)
        links_add(pome, {int(area.y) + row, int(area.x)}, runes[:], starts[:], 0)
    }
}

// The link nearest the lit one, else the caret, else the region's edge, lit; false when none is
// that way. From nothing lit, up and down light the leftmost link on the nearest row.
link_light :: proc(pome: ^Pome, direction: links.Direction) -> bool {
    region := pome.command_line.typing ? pome.pane.rect : pome.area
    rows := [2]int{int(region.y), int(region.y + region.h)}
    from, is_lit := pome.lit.?
    first := !is_lit || from.row < rows[0] || from.row >= rows[1]
    if first {
        _, has_text := area_text(pome)
        switch {
        case !pome.command_line.typing && has_text:
            from = caret_cell(pome)
        case direction == .Down || direction == .Right:
            from = {rows[0] - 1, -1}
        case:
            from = {rows[1], int(region.x + region.w)}
        }
    }
    index, found := links.nearest(&pome.found, from, direction, rows)
    if first && (direction == .Up || direction == .Down) {
        index, found = links.leftmost(&pome.found, from.row, direction, rows)
    }
    if !found {
        return false
    }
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
