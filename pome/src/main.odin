// pome: one view at a time, no chrome: the editor, files or the terminal. The root ws.md has the plan.
package pome

import "core:fmt"
import "core:os"
import "core:path/filepath"
import piece "libs:libpiece/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:helix"
import "pear:host"
import "pear:terminal"
import "pear:text"
import "links"

VERSION :: #config(VERSION, 0)  // VERSION's two digits, from build.sh
NOTICES :: #load("../build/NOTICES", cstring)  // tools/notices.sh writes it
README :: #load("../README.md", cstring)

Pome :: struct {
    using shared:  host.Host,
    configuration: Configuration,
    documents:     [DOCUMENTS_MAX]text.Text,  // the open ones, oldest first
    document_count: int,
    shown:         int,  // into documents
    back, forward: Places,
    found:         links.Found,  // in the rows drawn last
    body:          mu.Rect,  // the shown text's, drawn last
    area:          mu.Rect,  // the shown view's, drawn last
    pane:          Pane,
    unsaved_kept:  [DOCUMENTS_MAX]u64,  // a hash of each document's text in its ring, 0 for none
    unsaved_timer: ui.Timer,
    unsaved_due_set: bool,
    view:          View,
    files:         Files,
    watch:         ui.Watch,  // the folders the listing was in
    terminal:      terminal.Terminal,
    terminal_opened: bool,
    ghost:         int,  // the candidate up and down reached, for ghost_for
    ghost_for:     ui.Fixed_Text(host.FIELD_BYTES),  // the text the ghost was found for
    lit:           Maybe(links.Cell),  // the link link mode's arrows lit
    linking:       bool,  // link mode, until a key not an arrow
    find_query:    ui.Fixed_Text(host.FIND_QUERY_BYTES),  // the last find's
}

// Too big for main's stack: its job pools are fixed.
@(private = "file")
instance: Pome

@(private = "file")
opening: string  // the path the first frame opens, once the config is read

main :: proc() {
    piece.information_flags("pome", VERSION, NOTICES, README)
    pome := &instance
    pome.app = {app_id = "pome", config_path = "pome/pome.conf", frame = frame, config = config_read, config_built_in = BUILT_IN}
    if len(os.args) > 2 {
        fmt.eprintln("usage: pome [FILE or FOLDER]")
        os.exit(1)
    }
    here := os.get_working_directory(context.temp_allocator) or_else "/"
    opening = len(os.args) == 2 ? filepath.abs(os.args[1]) or_else os.args[1] : here
    lua_start(pome)
    host.command_line_history_open(pome)
    ui.path_set(&pome.workspace, here)
    host.language_servers_start(pome)
    ui.timer_open(&pome.unsaved_timer)
    ui.watch_open(&pome.watch)
    code := ui.run(pome)
    unsaved_write(pome)
    helix.language_servers_stop(pome.language_servers)
    os.exit(code)
}

// The shown view over all but the bottom row; the strip under it.
frame :: proc(app: ^ui.App) {
    pome := (^Pome)(app)
    ctx := pome.ctx
    if ui.non_modifier_key_pressed(pome) || ctx.mouse_pressed_bits != {} {
        host.message_clear(pome)  // a message stays until the next input
    }
    if opening != "" {
        if problem, opened := unsaved_reopen(pome, opening); !opened {
            fmt.eprintln("pome:", problem)
            ui.quit(pome)
            return
        }
        opening = ""
    }
    unsaved_take(pome)
    files_take(pome)
    listings_follow(pome)
    host.runs_take(pome)
    host.grammar_builds_take(pome)
    host.language_servers_take(pome)
    columns, rows := i32(pome.screen.columns), i32(pome.screen.rows)
    under := pome.command_line.typing ? max(rows / 3, 3) : 1  // the pane, its last row the strip
    area := mu.Rect{0, 0, columns, max(rows - under, 1)}
    host.popups_draw(pome)
    find_popup_draw(pome, area)
    if shown, has_text := area_text(pome); has_text && !pome.command_line.typing {
        text.completion_keys_take(pome, shown)
    }
    links_take(pome)
    binds_take(pome)
    links.clear(&pome.found)
    pome.area = area
    if pome.view == .Terminal {
        terminal_draw(pome, area)
        terminal_links_scan(pome, area)
    } else if shown, has_text := area_text(pome); has_text {  // a bind may have shown another
        mu.layout_set_next(ctx, area, false)
        mu.layout_begin_column(ctx)
        text.draw(pome, shown)
        mu.layout_end_column(ctx)
        links_scan(pome, shown, text.body_of(shown, area))
    } else {
        mu.draw_text(ctx, nil, "nothing open: alt+f lists files", {0, 0}, ctx.style.colors[.TEXT])
    }
    pome.pane.rect = {}
    if under > 1 {
        pane_draw(pome, {0, area.h, columns, under - 1})
    }
    links_draw(pome)
    strip_draw(pome, {0, rows - 1, columns, 1})
}

// A message, else the text's status; the command line takes the strip while it is typed in.
@(private = "file")
strip_draw :: proc(pome: ^Pome, rect: mu.Rect) {
    if pome.command_line.typing {
        if typed, entered := command_line_draw(pome, rect); entered {
            host.field_open(pome, &pome.command_line, "")  // the pane stays, on the new run
            pane_line_start(pome, typed)
        }
        return
    }
    status := host.message_text(pome)
    if status == "" && pome.linking {
        status = "links: arrows light one, enter follows it, any other key leaves"
    } else if shown, has_text := area_text(pome); status == "" && has_text {
        status = text.status(shown)
    } else if status == "" && pome.view == .Terminal {
        status = terminal.status(&pome.terminal)
    }
    mu.draw_text(pome.ctx, nil, ui.label_cut(status, int(rect.w)), {rect.x, rect.y}, pome.ctx.style.colors[.TEXT])
}
