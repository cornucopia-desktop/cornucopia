// A shell on a pty, through libterminal. The workspace terminal sets the workspace; any tab can
// be another.
package terminal

import "core:fmt"
import "core:strings"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

Terminal :: struct {
    shell:    libterminal.Terminal,
    starting: Maybe(string),  // typed into the shell once it starts
}

// A shell that starts in folder the first time it shows.
open :: proc(terminal: ^Terminal, folder: string) {
    // (hole path-fixed) folder cloned into libterminal's shell; a Path there, and starting a [COMMAND_CAPACITY]u8.
    terminal.shell.folder = strings.clone(folder)
}

// A shell in folder that runs program on path once it starts.
open_on_file :: proc(terminal: ^Terminal, folder, program, path: string) -> Maybe(Refusal) {
    quoted, ok := libterminal.quote(path)
    if !ok {
        return .Unquotable
    }
    open(terminal, folder)
    terminal.starting = strings.concatenate({program, " ", quoted})
    return nil
}

// Hangs up its shell.
close :: proc(terminal: ^Terminal) {
    libterminal.close(&terminal.shell)
    delete(terminal.shell.folder)
    if command, waiting := terminal.starting.?; waiting {
        delete(command)
    }
}

// The shell's working folder; none before it starts. Temp-allocated.
folder :: proc(terminal: ^Terminal) -> (path: string, ok: bool) {
    return libterminal.folder(&terminal.shell)
}

Refusal :: enum {
    Not_Started,
    Busy,
    Unquotable,
}

REFUSAL_TEXTS := [Refusal]string {
    .Not_Started = "its shell has not started",
    .Busy        = "a job is running",
    .Unquotable  = "the path cannot be quoted",
}

// A cd typed into the shell.
go :: proc(terminal: ^Terminal, folder: string) -> Maybe(Refusal) {
    quoted, ok := libterminal.quote(folder)
    if !ok {
        return .Unquotable
    }
    return run(terminal, strings.concatenate({"cd ", quoted}, context.temp_allocator))
}

// command typed into the shell and entered.
run :: proc(terminal: ^Terminal, command: string) -> Maybe(Refusal) {
    if terminal.shell.handle == nil {
        return .Not_Started
    }
    if libterminal.busy(terminal.shell.handle) {
        return .Busy
    }
    libterminal.send(&terminal.shell, strings.concatenate({command, "\r"}, context.temp_allocator))
    return nil
}

// text on the screen in place of the prompt's line, and the prompt drawn again below.
print :: proc(terminal: ^Terminal, text: string) -> Maybe(Refusal) {
    if terminal.shell.handle == nil {
        return .Not_Started
    }
    if libterminal.busy(terminal.shell.handle) {
        return .Busy
    }
    libterminal.print(&terminal.shell, text)
    return nil
}

// exit, or a hangup from outside.
ended :: proc(terminal: ^Terminal) -> bool {
    return terminal.shell.handle != nil && libterminal.ended(terminal.shell.handle)
}

// Its folder, and whether a job runs. Temp-allocated.
status :: proc(terminal: ^Terminal) -> string {
    folder, known := folder(terminal)
    switch {
    case !known:
        return "its shell has not started"
    case busy(terminal):
        return fmt.tprintf("%s  a job is running", folder)
    }
    return folder
}

busy :: proc(terminal: ^Terminal) -> bool {
    return terminal.shell.handle != nil && libterminal.busy(terminal.shell.handle)
}

// bytes as a paste though they would run as typed, once the user says so; see draw.
paste_unsafe :: proc(terminal: ^Terminal, bytes: []u8) -> Maybe(Refusal) {
    if terminal.shell.handle == nil {
        return .Not_Started
    }
    libterminal.paste_unsafe(&terminal.shell, bytes)
    return nil
}

// The shell starts the first time it shows. It gets the keys while nothing else has them,
// except with alt held: those are pearuser's. A paste that would run as typed is not sent but
// given back, for the user to say yes to.
draw :: proc(app: ^ui.App, terminal: ^Terminal) -> (unsafe_paste: []u8, refused: bool) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    if !libterminal.ready(&terminal.shell, app, u16(area.w), u16(area.h)) {
        mu.draw_text(ctx, nil, "no shell starts", {area.x, area.y}, ctx.style.colors[.TEXT])
        return
    }
    if command, waiting := terminal.starting.?; waiting {
        run(terminal, command)
        delete(command)
        terminal.starting = nil
    }
    if ctx.focus_id == 0 && .ALT not_in ctx.key_down_bits {
        libterminal.send_keys(&terminal.shell, app, libterminal.keys(&terminal.shell, app))
    }
    if bytes, arrived := libterminal.pasted(&terminal.shell, app); arrived {
        if !libterminal.paste(&terminal.shell, bytes) {
            unsafe_paste, refused = bytes, true
        } else {
            delete(bytes)
        }
    }
    libterminal.draw(&terminal.shell, app, area)
    return
}
