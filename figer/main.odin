// figer: the launcher and configurer. One sc2 program; every home is one file in this folder.
// ws.md has the plan.
package figer

import "core:os"
import "core:slice"
import "core:strings"
import ui "../libsc2ui"
import "../libsc2ui/sc2"

DEFAULT_HOME :: "apps"
COMMAND_ROWS :: 3
COLUMNS :: 100
ROWS :: 30

// One file in this folder: a :name that owns the area while it heads the query. The file's
// @(init) proc appends it to homes.
Home :: struct {
    name:  string,
    frame: proc(figer: ^Figer, query: string),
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

// (hole area-swap :tags figer :needs (frame-draw terminal-open)) no swap key; one key should flip figer.area between the home and the terminal.
frame :: proc(app: ^ui.App) {
    figer := (^Figer)(app)
    frame_draw(figer)
    if figer.area == .Terminal {
        terminal_draw(figer)
        return
    }
    home, rest := route(string(figer.query[:figer.query_length]))
    if home.frame != nil {
        home.frame(figer, rest)
    }
}

// (hole frame-draw :tags figer :sev blocker) draws nothing; the query row taking typed text by the merged flow, both rules and the CL rows go here.
frame_draw :: proc(figer: ^Figer) {
}

say :: proc(figer: ^Figer, line: string) {
    copy(figer.said[:], figer.said[1:])
    figer.said[COMMAND_ROWS - 1] = line
}

open :: proc(figer: ^Figer, name: string) {
    figer.query_length = copy(figer.query[:], strings.concatenate({":", name, " "}, context.temp_allocator))
}
