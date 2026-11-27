// A shell on a pty, through libterminal. t0 sets the workspace; any tab can be another.
package terminal

import "core:strings"
import libterminal "../../../libterminal/src"
import ui "../../../libsc2ui/src"
import mu "../../../vendor/microui"

Terminal :: struct {
    shell: libterminal.Terminal,
}

// The shell's working folder; none before it starts. Temp-allocated.
folder :: proc(terminal: ^Terminal) -> (path: string, ok: bool) {
    return libterminal.folder(&terminal.shell)
}

// A cd typed into the shell, unless it has not started or a job is running.
go :: proc(terminal: ^Terminal, folder: string) {
    if terminal.shell.handle == nil || libterminal.busy(terminal.shell.handle) {
        return
    }
    if quoted, ok := libterminal.quote(folder); ok {
        libterminal.send(&terminal.shell, strings.concatenate({"cd ", quoted, "\r"}, context.temp_allocator))
    }
}

// The shell starts the first time it shows. It gets the keys while nothing else has them,
// except with alt held: those are pearuser's.
draw :: proc(app: ^ui.App, terminal: ^Terminal) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    if !libterminal.ready(&terminal.shell, app, u16(area.w), u16(area.h)) {
        mu.draw_text(ctx, nil, "no shell starts", {area.x, area.y}, ctx.style.colors[.TEXT])
        return
    }
    if ctx.focus_id == 0 && .ALT not_in ctx.key_down_bits {
        libterminal.send(&terminal.shell, libterminal.keys(app))
    }
    libterminal.draw(&terminal.shell, app, area)
}
