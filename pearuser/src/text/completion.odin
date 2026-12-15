// A completion list under the caret: what its servers offered for the word before it, narrowed by
// neo_frizbee as the word is typed on. While it is up it takes its keys before any bind: Up and
// Down move its cursor, which starts on the top row; Tab and Return put in the cursor's row;
// Escape closes it. Anything but typing in the word closes it too.
package text

import "core:mem/virtual"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../fff"
import "../helix"

COMPLETION_ROWS :: 8
COMPLETION_COLUMNS :: 60  // at most
COMPLETION_MATCHES :: 200

// Its arena holds the offers and the query.
Completion :: struct {
    start:  int,  // the char the completed word starts at
    offers: []helix.Offer,
    shown:  [dynamic]int,  // into offers, best first for query
    // (hole query-fixed) query cloned into the arena per keystroke, which grows until close; a [WORD_CAPACITY :: 256]u8. shown, capped by COMPLETION_MATCHES, a fixed array too.
    query:  string,
    cursor: int,  // into shown
    top:    int,  // the first row of shown in view
    arena:  virtual.Arena,
}

// Where typing left the text while a completion is asked for or shown: a change by anything else
// closes it.
Typed_Mark :: struct {
    caret, length: int,
}

// Typed went in before the caret: in a word, a list narrows; else it closes, and a completion is
// asked for if typed is the start of one.
@(private)
completion_typed :: proc(text: ^Text, typed: string) {
    servers, served := text.servers.?
    if !served {
        return
    }
    if _, listed := text.completion.?; listed && all_word(typed) {
        mark(text)
        return
    }
    completion_close(text)
    if !text.completing {
        return
    }
    last: rune
    for character in typed {
        last = character
    }
    helix.language_servers_typed(servers, text.document, last)
    mark(text)
}

// A list at the caret from its servers, in place of any. Nothing when no server follows it.
complete :: proc(text: ^Text) {
    servers, served := text.servers.?
    if !served {
        return
    }
    completion_close(text)
    helix.language_servers_complete(servers, text.document)
    mark(text)
}

// While its list is up: this tick's presses of its keys act on it, and nothing after sees them.
// The cursor wraps from the last row to the first.
completion_keys_take :: proc(app: ^ui.App, text: ^Text) {
    listed, has := text.completion.?
    if !has || len(listed.shown) == 0 {
        return
    }
    presses := ui.navigation_presses(app)
    for key in ([]ui.Navigation{.UP, .DOWN, .TAB, .ENTER, .ESCAPE}) {
        ui.navigation_take(app, key)
    }
    switch {
    case presses[.ESCAPE] > 0:
        completion_close(text)
    case presses[.TAB] > 0 || presses[.ENTER] > 0:
        helix.language_servers_completion_accept(text.servers.?, text.document, listed.shown[listed.cursor])
        completion_close(text)
        text.moved = true
    case:
        listed.cursor = (listed.cursor + presses[.DOWN] - presses[.UP]) %% len(listed.shown)
        listed.top = clamp(listed.top, listed.cursor - COMPLETION_ROWS + 1, listed.cursor)
    }
}

// The list goes, and any completion asked for is not waited on.
completion_close :: proc(text: ^Text) {
    text.typed_mark = nil
    if servers, served := text.servers.?; served {
        helix.language_servers_completion_close(servers, text.document)
    }
    listed, has := text.completion.?
    if !has {
        return
    }
    delete(listed.shown)
    virtual.arena_destroy(&listed.arena)
    free(listed)
    text.completion = nil
}

// Before a draw: a change since typing closes it; else a list that came back is taken and
// narrowed to the word before the caret, or closed when nothing matches.
@(private)
completion_update :: proc(text: ^Text) {
    mark_left, marked := text.typed_mark.?
    if !marked {
        return
    }
    if mark_left != mark_now(text) {
        completion_close(text)
        return
    }
    if _, listed := text.completion.?; !listed && !completion_take(text) {
        return
    }
    listed := text.completion.?
    query, in_word := word_typed(text, listed.start)
    if !in_word {
        completion_close(text)
        return
    }
    if query != listed.query || len(listed.shown) == 0 {
        narrow(listed, query)
    }
    if len(listed.shown) == 0 {
        completion_close(text)
    }
}

// Its rows in view under the caret's line, else above it, from the word's start; the cursor's row
// lit.
@(private)
completion_draw :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) {
    listed, has := text.completion.?
    if !has || len(listed.shown) == 0 {
        return
    }
    start := position_of(text.document, listed.start)
    rows := min(len(listed.shown), COMPLETION_ROWS)
    in_view := listed.shown[listed.top:][:rows]
    label_width := 0
    for index in in_view {
        label_width = max(label_width, int(ui.text_width(nil, listed.offers[index].label)))
    }
    width := min(COMPLETION_COLUMNS, int(body.w))
    line_y := body.y + i32(start.line - text.top_line)
    box := mu.Rect{body.x + i32(max(cell_of(text.document, start) - text.left_cell, 0)), line_y + 1, i32(width), i32(rows)}
    box.x = min(box.x, body.x + body.w - box.w)
    side := ui.Side.Below
    if box.y + box.h > body.y + body.h {
        box.y, side = line_y - box.h, .Above
    }
    ui.overlay_begin(app, "text completion", box, side)
    ctx := app.ctx
    colors := ctx.style.colors
    dim := ui.color(ui.palette(app)[3])
    for index, row in in_view {
        offer := listed.offers[index]
        y := box.y + i32(row)
        ui.row_shade(ctx, {box.x, y, box.w, 1}, false, listed.top + row == listed.cursor)
        mu.draw_text(ctx, nil, ui.label_cut(offer.label, width), {box.x, y}, colors[.TEXT])
        if detail_x := label_width + 2; detail_x < width {
            first_line, _, _ := strings.partition(offer.detail, "\n")
            mu.draw_text(ctx, nil, ui.label_cut(first_line, width - detail_x), {box.x + i32(detail_x), y}, dim)
        }
    }
    ui.overlay_end(app)
}

@(private = "file")
completion_take :: proc(text: ^Text) -> bool {
    // (hole popup-inline) new'd per arrival; Maybe(Completion) inline in Text.
    listed := new(Completion)
    allocator := virtual.arena_allocator(&listed.arena)
    taken, arrived := helix.language_servers_completion_take(text.servers.?, text.document, allocator)
    if !arrived {
        virtual.arena_destroy(&listed.arena)
        free(listed)
        return false
    }
    listed.start, listed.offers = taken.start, taken.offers
    text.completion = listed
    return true
}

// Best first by fff's matcher; an empty query keeps the servers' order.
@(private = "file")
narrow :: proc(listed: ^Completion, query: string) {
    listed.query = strings.clone(query, virtual.arena_allocator(&listed.arena))
    listed.cursor, listed.top = 0, 0
    clear(&listed.shown)
    if query == "" {
        for index in 0 ..< len(listed.offers) {
            append(&listed.shown, index)
        }
        return
    }
    filters := make([]string, len(listed.offers), context.temp_allocator)
    for offer, index in listed.offers {
        filters[index] = offer.filter
    }
    append(&listed.shown, ..fff.fuzzy(query, filters, COMPLETION_MATCHES))
}

// The text from start to the caret, when that is on one line and all word characters, as helix's.
// Temp-allocated.
@(private = "file")
word_typed :: proc(text: ^Text, start: int) -> (word: string, ok: bool) {
    from, to := position_of(text.document, start), caret(text)
    if from.line != to.line || from.column > to.column {
        return
    }
    runes := line_runes(text.document, to.line)[from.column:to.column]
    for character in runes {
        if !word_character(character) {
            return
        }
    }
    return utf8.runes_to_string(runes, context.temp_allocator), true
}

@(private = "file")
mark :: proc(text: ^Text) {
    text.typed_mark = mark_now(text)
}

@(private = "file")
mark_now :: proc(text: ^Text) -> Typed_Mark {
    return {char_of(text.document, caret(text)), helix.char_count(text.document)}
}

@(private = "file")
all_word :: proc(typed: string) -> bool {
    for character in typed {
        if !word_character(character) {
            return false
        }
    }
    return true
}

@(private = "file")
word_character :: proc(character: rune) -> bool {
    return unicode.is_letter(character) || unicode.is_number(character) || character == '_'
}
