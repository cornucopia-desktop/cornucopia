// figer: the launcher and configurer. One sc2 program; every home is one file in this folder.
// ws.md has the plan.
package figer

import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import ui "../../libsc2ui/src"
import "../../libsc2ui/src/sc2"
import mu "../../vendor/microui"

DEFAULT_HOME :: "apps"
COMMAND_ROWS :: 3
FRAME_ROWS :: 1 + 1 + 1 + COMMAND_ROWS  // the query row, two rules and the CL
COLUMNS :: 100
ROWS :: 30

// One file in this folder: a :name that owns the area while it heads the query. The file's
// @(init) proc appends it to homes.
Home :: struct {
    name: string,
    body: union {
        Paged,
        Drawn,
    },
}

// A home whose page is its NAME.page: fill puts the query and the system into the record before
// the page draws, act takes each event after.
Paged :: struct {
    controls: []Control,
    record:   rawptr,
    fill:     proc(figer: ^Figer, query: string),
    act:      proc(figer: ^Figer, event: Event),
}

// A home the forms do not fit, which draws the area itself.
Drawn :: struct {
    frame: proc(figer: ^Figer, query: string),
}

paged :: proc(page: Page($Record), record: ^Record, fill: proc(figer: ^Figer, query: string), act: proc(figer: ^Figer, event: Event)) -> Paged {
    return {page.controls, record, fill, act}
}

homes: [dynamic]Home

Area :: enum {
    Home,
    Terminal,
}  // the area shown has the keys

Figer :: struct {
    using app:    ui.App,
    query:        [256]u8,
    query_length: int,
    area:         Area,
    said:         [COMMAND_ROWS]string,
    shown:        string,  // the home in the area, whose page the cursor is on
    cursor:       Page_Cursor,
}

main :: proc() {
    slice.sort_by(homes[:], proc(first, second: Home) -> bool { return first.name < second.name })
    surface := ui.Surface{kind = sc2.SURFACE_POPUP, position = sc2.POSITION_CENTER, columns = COLUMNS, rows = ROWS}
    figer := Figer{app = {app_id = "figer", surface = surface, frame = frame, config_built_in = #load("figer.conf", string)}}
    os.exit(ui.run(&figer))
}

// ":nm cafe" gives nm "cafe"; anything else goes whole to the default home.
route :: proc(query: string) -> (home: Home, rest: string) {
    if strings.has_prefix(query, ":") {
        name, _, after := strings.partition(query[1:], " ")
        for candidate in homes {
            if candidate.name == name {
                return candidate, after
            }
        }
    }
    for candidate in homes {
        if candidate.name == DEFAULT_HOME {
            return candidate, query
        }
    }
    return {}, query
}

// Escape closes figer from the home, unless a page's text field has the typing; in the terminal
// it is the shell's. Tab swaps the area.
frame :: proc(app: ^ui.App) {
    figer := (^Figer)(app)
    ctx := figer.ctx
    presses := ui.navigation_presses(figer)
    if presses[.ESCAPE] > 0 && figer.area == .Home && !figer.cursor.typing {
        ui.quit(figer)
    }
    if presses[.TAB] > 0 {
        figer.area = figer.area == .Home ? .Terminal : .Home
    }
    query_draw(figer)
    rule_draw(figer)
    mu.layout_row(ctx, {-1}, i32(area_rows(figer)))
    mu.layout_begin_column(ctx)
    if figer.area == .Terminal {
        terminal_draw(figer)
    } else {
        home_draw(figer)
    }
    mu.layout_end_column(ctx)
    rule_draw(figer)
    mu.layout_row(ctx, {-1}, 1)
    for line in figer.said {
        mu.label(ctx, line)
    }
}

home_draw :: proc(figer: ^Figer) {
    home, rest := route(string(figer.query[:figer.query_length]))
    if home.name != figer.shown {
        figer.shown, figer.cursor = home.name, {}
    }
    switch body in home.body {
    case Paged:
        body.fill(figer, rest)
        for event in page_draw(figer, body.controls, body.record) {
            body.act(figer, event)
        }
    case Drawn:
        body.frame(figer, rest)
    }
}

area_rows :: proc(figer: ^Figer) -> int {
    return max(int(figer.screen.rows) - FRAME_ROWS, 1)
}

// The query takes typed text while the home is shown and no text field of its page has the
// typing; space is then text, so no list sees it.
query_draw :: proc(figer: ^Figer) {
    ctx := figer.ctx
    taking := figer.area == .Home && !figer.cursor.typing
    if taking {
        typed := strings.to_string(ctx.text_input)
        figer.query_length += copy(figer.query[figer.query_length:], typed)
        if .BACKSPACE in ctx.key_pressed_bits && figer.query_length > 0 {
            _, size := utf8.decode_last_rune(figer.query[:figer.query_length])
            figer.query_length -= size
        }
        ui.navigation_take(figer, .SPACE)
    }
    mu.layout_row(ctx, {-1}, 1)
    rect := mu.layout_next(ctx)
    query := string(figer.query[:figer.query_length])
    mu.draw_text(ctx, nil, query, {rect.x, rect.y}, ctx.style.colors[.TEXT])
    if taking {
        mu.draw_rect(ctx, {rect.x + ctx.text_width(nil, query), rect.y, 1, 1}, ctx.style.colors[.TEXT])
    }
}

rule_draw :: proc(figer: ^Figer) {
    ctx := figer.ctx
    mu.layout_row(ctx, {-1}, 1)
    rect := mu.layout_next(ctx)
    rule := strings.repeat("─", int(rect.w), context.temp_allocator)
    mu.draw_text(ctx, nil, rule, {rect.x, rect.y}, ui.color(ui.palette(figer)[3]))
}

say :: proc(figer: ^Figer, line: string) {
    delete(figer.said[0])
    copy(figer.said[:], figer.said[1:])
    figer.said[COMMAND_ROWS - 1] = strings.clone(line)
}

open :: proc(figer: ^Figer, name: string) {
    figer.query_length = copy(figer.query[:], strings.concatenate({":", name, " "}, context.temp_allocator))
}
