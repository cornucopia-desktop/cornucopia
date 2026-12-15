// pome: one text at a time, no chrome. The root ws.md has the plan.
package pome

import "core:fmt"
import "core:os"
import piece "libs:libpiece/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:host"
import "pear:text"

VERSION :: #config(VERSION, 0)  // VERSION's two digits, from build.sh
NOTICES :: #load("../build/NOTICES", cstring)  // tools/notices.sh writes it
README :: #load("../README.md", cstring)

Pome :: struct {
    using shared: host.Host,
    shown:      text.Text,
}

main :: proc() {
    piece.information_flags("pome", VERSION, NOTICES, README)
    pome := Pome{shared = {name = "pome", app = {app_id = "pome", config_path = "cornucopia/global.conf", frame = frame}}}
    // (hole pome-listing :tags pome :sev gap) a folder, or no path, is refused; it should open as a listing edited as text, its edits applied on save.
    if len(os.args) != 2 {
        fmt.eprintln("usage: pome FILE")
        os.exit(1)
    }
    if problem := text.open(&pome.shown, os.args[1]); problem != nil {
        fmt.eprintfln("pome: cannot open %s: %s", os.args[1], os.error_string(problem))
        os.exit(1)
    }
    // (hole pome-highlight :tags pome :sev gap :needs host-text-open) no colors; pearuser's highlight_start is in package pearuser.
    // (hole pome-language-servers :tags pome :sev gap :needs host-text-open) the text is never served; pearuser's language servers start in package pearuser.
    // (hole pome-server :tags pome :sev gap) one process per text; should serve windows from fds sent over its socket, a thread and a Pome each, documents, Lua and language servers shared.
    os.exit(ui.run(&pome))
}

// The text over all but the bottom row; the strip under it.
frame :: proc(app: ^ui.App) {
    pome := (^Pome)(app)
    ctx := pome.ctx
    columns, rows := i32(pome.screen.columns), i32(pome.screen.rows)
    mu.layout_set_next(ctx, {0, 0, columns, max(rows - 1, 1)}, false)
    mu.layout_begin_column(ctx)
    text.draw(pome, &pome.shown)
    mu.layout_end_column(ctx)
    // (hole pome-command-line :tags pome :sev gap :needs (host-command-line host-binds host-popups host-primitives)) the strip only shows the status; it should take a pearline line, and its binds and popups, as pearuser's does.
    status := pome.message.? or_else text.status(&pome.shown)
    mu.draw_text(ctx, nil, ui.label_cut(status, int(columns)), {0, rows - 1}, ctx.style.colors[.TEXT])
}
