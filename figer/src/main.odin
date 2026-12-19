// figer: the launcher and configurer. One sc2 program; every home is one file in this folder.
// ws.md has the plan.
package figer

import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import kipp "libs:libkipp/src"
import piece "libs:libpiece/src"
import shapes "libs:libshapes/src"
import ui "libs:libsc2ui/src"
import "libs:libsc2ui/src/sc2"
import mu "../../vendor/microui"

DEFAULT_HOME :: "apps"
COMMAND_ROWS :: 3
FRAME_ROWS :: 1 + 1 + 1 + COMMAND_ROWS  // the query row, two rules and the CL
// (hole figer-popup-size :tags (figer post-release-feature) :sev polish) popup size is hardcoded to 100 by 30 cells with no config override or clamping to smaller monitors.
COLUMNS :: 100
ROWS :: 30
PROMPT :: " >"
GUTTER_COLUMNS :: 2  // under the prompt: the jump keys

// (hole figer-backend-abstraction :tags (figer post-release-feature) :sev gap) pkg, svc and nm fuse UI state and page data models directly to xbps, dinit and nmcli and register unconditionally in @(init); each needs a backend interface and startup probing so non-Void systems can switch backends or hide unavailable homes.
// One file in this folder: a :name that owns the area while it heads the query. The file's
// @(init) proc appends it to homes.
Home :: struct {
    name: string,
    body: union {
        Paged,
        Drawn,
    },
    jump: bool,  // the 1 to 9 gutter, for a home of long lists
}

// A home whose page is its NAME.page: start runs the first time it shows, or each time for a
// watched one, whose watches stop when another home shows; fill puts the query and
// the system into the record before the page draws, act takes each event after.
Paged :: struct {
    controls: []Control,
    record:   rawptr,
    start:    proc(figer: ^Figer),
    fill:     proc(figer: ^Figer, query: string),
    act:      proc(figer: ^Figer, event: Event),
    watched:  bool,
}

// A home the forms do not fit, which draws the area itself.
Drawn :: struct {
    frame: proc(figer: ^Figer, query: string),
}

paged :: proc(page: Page($Record), record: ^Record, start: proc(figer: ^Figer), fill: proc(figer: ^Figer, query: string), act: proc(figer: ^Figer, event: Event), watched := false) -> Paged {
    return {page.controls, record, start, fill, act, watched}
}

homes: [dynamic]Home
homes_started: map[string]bool  // by name

Area :: enum {
    Home,
    Terminal,
}  // the area shown has the keys

// Ctrl+1 to 9 twice: the first picks a row spread down the area, the second one of the nine
// rows around it, which the page then takes as a click. Between the two is a mode.
Jump_Stage :: enum {
    Spread,
    Around,
    Taken,
}

Jump :: struct {
    stage:  Jump_Stage,
    center: int,  // the area row the around stage sits on
    target: i32,  // the screen row taken
}

Figer :: struct {
    using app:    ui.App,
    query:        [256]u8,
    query_length: int,
    area:         Area,
    said:         [COMMAND_ROWS]Text,
    shown:        string,  // the home in the area, whose page the cursor is on
    cursor:       Page_Cursor,
    jump:         Jump,
}

VERSION :: #config(VERSION, 0)  // VERSION's two digits, from build.sh
#assert(VERSION > 0, "build with -define:VERSION=NN, as build.sh does")
NOTICES :: #load("../build/NOTICES", cstring)  // tools/notices.sh writes it
README :: #load("../README.md", cstring)

main :: proc() {
    piece.information_flags("figer", VERSION, NOTICES, README)
    root_shield()
    slice.sort_by(homes[:], proc(first, second: Home) -> bool { return first.name < second.name })
    surface := ui.Surface{kind = sc2.SURFACE_POPUP, position = sc2.POSITION_CENTER, columns = COLUMNS, rows = ROWS}
    figer := Figer{app = {app_id = "figer", config_path = "cornucopia/global.conf", surface = surface, frame = frame}}
    if len(os.args) == 2 && os.args[1] == "--install" do os.exit(install())
    if len(os.args) == 2 && os.args[1] == "--uninstall" do os.exit(uninstall())
    // figer :NAME [QUERY] opens on that home
    if len(os.args) >= 2 && strings.has_prefix(os.args[1], ":") {
        query := strings.join({os.args[1], strings.join(os.args[2:], " ", context.temp_allocator)}, " ", context.temp_allocator)
        figer.query_length = copy(figer.query[:], query)
    }
    if figer_ask(string(figer.query[:figer.query_length])) {
        ui.close_unshown(&figer)
        os.exit(0)
    }
    kippsrv_start()
    code := ui.run(&figer)
    watches_stop()
    os.exit(code)
}

// ":nm cafe" gives nm "cafe"; ":nm" with no space and anything else go whole to the default home.
route :: proc(query: string) -> (home: Home, rest: string) {
    if strings.has_prefix(query, ":") && strings.contains(query, " ") {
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

// A second figer's query opens its home; a request for the home shown does nothing (decision 21).
request_take :: proc(figer: ^Figer, query: string) {
    home, _ := route(query)
    if figer.area == .Home && home.name == figer.shown {
        return
    }
    figer.query_length = copy(figer.query[:], query)
    figer.area = .Home
}

// Escape closes figer from the home, unless a page's text field or the password has the typing;
// in the terminal it is the shell's. Tab swaps the area.
frame :: proc(app: ^ui.App) {
    figer := (^Figer)(app)
    ctx := figer.ctx
    if kippsrv_take() {
        for event in kippsrv.events {
            if event.topic == "figer/request" {
                request_take(figer, kipp.value(event.payload, "query"))
            }
        }
    }
    jump_leave(figer)
    root_end(figer)
    presses := ui.navigation_presses(figer)
    if presses[.ESCAPE] > 0 && figer.area == .Home && !figer.cursor.typing && !root_asking() {
        ui.quit(figer)
    }
    if presses[.TAB] > 0 {
        figer.area = figer.area == .Home ? .Terminal : .Home
    }
    query_draw(figer)
    rule_draw(figer)
    mu.layout_row(ctx, {GUTTER_COLUMNS, -1}, i32(area_rows(figer)))
    gutter := mu.layout_next(ctx)
    mu.layout_begin_column(ctx)
    if figer.area == .Terminal {
        terminal_draw(figer)
    } else if root_asking() {
        root_draw(figer)
    } else {
        home, _ := route(string(figer.query[:figer.query_length]))
        if home.jump {
            jump_take(figer, gutter)
        }
        home_draw(figer)
        if home.jump {
            figer.jump.stage = figer.jump.stage == .Taken ? .Spread : figer.jump.stage
            jump_draw(figer, gutter)
        }
    }
    mu.layout_end_column(ctx)
    rule_draw(figer)
    mu.layout_row(ctx, {-1}, 1)
    for &line in figer.said {
        mu.label(ctx, text_string(&line))
    }
}

home_draw :: proc(figer: ^Figer) {
    home, rest := route(string(figer.query[:figer.query_length]))
    entered := home.name != figer.shown
    if entered {
        watches_stop()
        figer.shown, figer.cursor = home.name, {}
    }
    switch body in home.body {
    case Paged:
        if !homes_started[home.name] || (entered && body.watched) {
            homes_started[home.name] = true
            body.start(figer)
        }
        // rows change only in fill, so an event's row indexes the rows act reads
        body.fill(figer, rest)
        for event in page_draw(figer, body.controls, body.record) {
            body.act(figer, event)
        }
    case Drawn:
        body.frame(figer, rest)
    }
}

// Any other key, a click, or letting go of ctrl leaves the mode; an escape that does is taken.
jump_leave :: proc(figer: ^Figer) {
    ctx := figer.ctx
    _, digit := ui.ctrl_digit(figer)
    if figer.jump.stage != .Around || digit {
        return
    }
    if .CTRL not_in ctx.key_down_bits || ui.non_ctrl_key_pressed(figer) || ctx.mouse_pressed_bits != {} {
        figer.jump.stage = .Spread
        ui.navigation_take(figer, .ESCAPE)
    }
}

jump_take :: proc(figer: ^Figer, gutter: mu.Rect) {
    digit, typed := ui.ctrl_digit(figer)
    if !typed {
        return
    }
    switch figer.jump.stage {
    case .Spread, .Taken:
        figer.jump = {stage = .Around, center = jump_spread_row(digit, int(gutter.h))}
    case .Around:
        figer.jump = {stage = .Taken, target = gutter.y + i32(jump_around_top(figer.jump.center, int(gutter.h)) + digit - 1)}
    }
}

// The keys 1 to 9 down the gutter, each in its place along the scheme's accents.
jump_draw :: proc(figer: ^Figer, gutter: mu.Rect) {
    for digit in 1 ..= 9 {
        row := figer.jump.stage == .Around ? jump_around_top(figer.jump.center, int(gutter.h)) + digit - 1 : jump_spread_row(digit, int(gutter.h))
        if row >= int(gutter.h) {
            continue
        }
        look := shapes.colored(ui.accent(figer, digit - 1, 8))
        ui.glyph_box(figer, {gutter.x, gutter.y + i32(row), GUTTER_COLUMNS, 1}, look, rune('0' + digit), ui.color_word(figer.ctx.style.colors[.TEXT]))
    }
}

jump_spread_row :: proc(digit, rows: int) -> int {
    return (digit - 1) * (rows - 1) / 8
}

// The first of the nine rows around center, kept inside the area.
jump_around_top :: proc(center, rows: int) -> int {
    return clamp(center - 4, 0, max(rows - 9, 0))
}

area_rows :: proc(figer: ^Figer) -> int {
    return max(int(figer.screen.rows) - FRAME_ROWS, 1)
}

// The query takes typed text while the home is shown and no text field of its page, nor the
// password, has the typing; space is then text, so no list sees it.
query_draw :: proc(figer: ^Figer) {
    ctx := figer.ctx
    taking := figer.area == .Home && !figer.cursor.typing && !root_asking()
    if taking && .CTRL not_in ctx.key_down_bits {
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
    mu.draw_text(ctx, nil, PROMPT, {rect.x, rect.y}, ctx.style.colors[.TEXT])
    start := rect.x + ctx.text_width(nil, PROMPT)
    mu.draw_text(ctx, nil, query, {start, rect.y}, ctx.style.colors[.TEXT])
    if taking {
        mu.draw_rect(ctx, {start + ctx.text_width(nil, query), rect.y, 1, 1}, ctx.style.colors[.TEXT])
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
    copy(figer.said[:], figer.said[1:])
    last := &figer.said[COMMAND_ROWS - 1]
    last.length = copy(last.buffer[:], line)
}

open :: proc(figer: ^Figer, name: string) {
    figer.query_length = copy(figer.query[:], strings.concatenate({":", name, " "}, context.temp_allocator))
}
