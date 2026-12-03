// The binding for terminal.h, and what figer and pearuser share around it: the keys a shell
// gets and the cells drawn.
package libterminal

import "core:strings"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

foreign import terminal_library {"../build/libterminal.a", "../vendor/ghostty/zig-out/lib/libghostty-vt.a"}

Handle :: struct {}

OWN_FOREGROUND :: 1 << 0
OWN_BACKGROUND :: 1 << 1
WIDE :: 1 << 2
SPACER :: 1 << 3
BOLD :: 1 << 4
ITALIC :: 1 << 5
UNDERLINE :: 1 << 6

FACE_FLAGS := [ui.Face_Mark]u32 {
    .Bold      = BOLD,
    .Italic    = ITALIC,
    .Underline = UNDERLINE,
}

Cell :: struct {
    codepoint:              rune,
    foreground, background: u32,
    flags:                  u32,
}

View :: struct {
    cells:                     [^]Cell,
    cursor_column, cursor_row: u16,
    cursor_shown:              bool,
}

@(default_calling_convention = "c", link_prefix = "terminal_")
foreign terminal_library {
    open :: proc(columns, rows: u16, folder: cstring) -> ^Handle ---
    @(link_name = "terminal_close")
    close_handle :: proc(handle: ^Handle) ---
    wait :: proc(handle: ^Handle) -> bool ---
    @(link_name = "terminal_send")
    send_bytes :: proc(handle: ^Handle, bytes: [^]u8, length: uint) ---
    @(link_name = "terminal_print")
    print_bytes :: proc(handle: ^Handle, bytes: [^]u8, length: uint) ---
    resize :: proc(handle: ^Handle, columns, rows: u16) ---
    scroll :: proc(handle: ^Handle, rows: i32) ---
    scroll_bottom :: proc(handle: ^Handle) ---
    @(link_name = "terminal_folder")
    folder_read :: proc(handle: ^Handle, path: [^]u8, size: uint) ---
    ended :: proc(handle: ^Handle) -> bool ---
    busy :: proc(handle: ^Handle) -> bool ---
    theme_set :: proc(handle: ^Handle, base16: ^[16]u32) ---
    view_take :: proc(handle: ^Handle, view: ^View) ---
}

Terminal :: struct {
    folder:        string,  // where the shell starts; set before the first ready
    handle:        ^Handle,
    columns, rows: u16,
    cells:         []Cell,
    base16:        [16]u32,  // as last given to the vt
}

// What the navigation keys send; return, escape, backspace and ctrl's codes come as text.
NAVIGATION_SEQUENCES := [ui.Navigation]string {
    .UP        = "\x1b[A",
    .DOWN      = "\x1b[B",
    .RIGHT     = "\x1b[C",
    .LEFT      = "\x1b[D",
    .HOME      = "\x1b[H",
    .END       = "\x1b[F",
    .PAGE_UP   = "\x1b[5~",
    .PAGE_DOWN = "\x1b[6~",
    .ENTER     = "",
    .SPACE     = "",
    .ESCAPE    = "",
    .TAB       = "",
}

// Starts the shell the first time, then keeps it at this size and in the theme's colors; false
// when no shell starts.
ready :: proc(terminal: ^Terminal, app: ^ui.App, columns, rows: u16) -> bool {
    base16 := ui.palette(app)
    if terminal.handle == nil {
        terminal.handle = open(columns, rows, strings.clone_to_cstring(terminal.folder, context.temp_allocator))
        if terminal.handle == nil {
            return false
        }
        theme_set(terminal.handle, &base16)
        terminal.base16 = base16
        ui.reader_start(terminal.handle, proc(handle: ^Handle) -> bool { return wait(handle) })
    } else if columns != terminal.columns || rows != terminal.rows {
        resize(terminal.handle, columns, rows)
    }
    if base16 != terminal.base16 {
        theme_set(terminal.handle, &base16)
        terminal.base16 = base16
    }
    if columns != terminal.columns || rows != terminal.rows {
        delete(terminal.cells)
        terminal.cells = make([]Cell, int(columns) * int(rows))
        terminal.columns, terminal.rows = columns, rows
    }
    return true
}

// Hangs up the shell; terminal can be started again.
close :: proc(terminal: ^Terminal) {
    if terminal.handle != nil {
        close_handle(terminal.handle)
    }
    delete(terminal.cells)
    terminal^ = {folder = terminal.folder}
}

// The bytes this tick's keys make, as a shell takes them; page up and down with shift are
// history_page's. Temp-allocated.
keys :: proc(app: ^ui.App) -> string {
    made := strings.builder_make(context.temp_allocator)
    shift := .SHIFT in app.ctx.key_down_bits
    for codepoint in ui.text_typed(app) {
        if codepoint == 0x08 {
            strings.write_byte(&made, 0x7f)
        } else if codepoint == '\r' && shift {
            // shift+return as alt+return, the newline in claude code, zsh and fish
            strings.write_string(&made, "\x1b\r")
        } else {
            strings.write_rune(&made, codepoint)
        }
    }
    presses := ui.navigation_presses(app)
    if shift {
        presses[.PAGE_UP], presses[.PAGE_DOWN] = 0, 0
    }
    for sequence, key in NAVIGATION_SEQUENCES {
        for _ in 0 ..< presses[key] {
            strings.write_string(&made, sequence)
        }
    }
    return strings.to_string(made)
}

// Shift with page up or down moves the view a screen through the history.
history_page :: proc(terminal: ^Terminal, app: ^ui.App) {
    if .SHIFT not_in app.ctx.key_down_bits {
        return
    }
    presses := ui.navigation_presses(app)
    pages := presses[.PAGE_DOWN] - presses[.PAGE_UP]
    if pages != 0 {
        scroll(terminal.handle, i32(pages * int(terminal.rows)))
    }
}

// The wheel over area moves the view three lines a notch through the history.
// (hole terminal-wheel-to-program :tags (pearuser figer) :sev gap) on the alternate screen there is no history, so the wheel does nothing: it is not sent to the program, as ghostty's mouse encoder would.
history_wheel :: proc(terminal: ^Terminal, app: ^ui.App, area: mu.Rect) {
    ctx := app.ctx
    if !mu.mouse_over(ctx, area) {
        return
    }
    lines := int(ctx.scroll_delta.y) * 3 / 8
    ctx.scroll_delta.y = 0
    if lines != 0 {
        scroll(terminal.handle, i32(lines))
    }
}

// The shell's working folder as last seen, after it has ended too; none before it starts.
// Temp-allocated.
folder :: proc(terminal: ^Terminal) -> (path: string, ok: bool) {
    if terminal.handle == nil {
        return
    }
    buffer := make([]u8, 4096, context.temp_allocator)
    folder_read(terminal.handle, raw_data(buffer), len(buffer))
    return string(cstring(raw_data(buffer))), true
}

// bytes to the shell, with the view back down where it writes.
send :: proc(terminal: ^Terminal, bytes: string) {
    if len(bytes) > 0 {
        scroll_bottom(terminal.handle)
        send_bytes(terminal.handle, raw_data(bytes), uint(len(bytes)))
    }
}

// bytes on the screen in place of the prompt's line, and the prompt drawn again below.
print :: proc(terminal: ^Terminal, bytes: string) {
    print_bytes(terminal.handle, raw_data(bytes), uint(len(bytes)))
}

// The screen as it stands, from area's top left.
draw :: proc(terminal: ^Terminal, app: ^ui.App, area: mu.Rect) {
    view := View{cells = raw_data(terminal.cells)}
    view_take(terminal.handle, &view)
    ctx := app.ctx
    for row in 0 ..< int(terminal.rows) {
        cells := terminal.cells[row * int(terminal.columns):][:terminal.columns]
        for &cell, column in cells {
            if cell.flags & SPACER != 0 {
                continue
            }
            at := mu.Rect{area.x + i32(column), area.y + i32(row), cell.flags & WIDE != 0 ? 2 : 1, 1}
            cursor := view.cursor_shown && int(view.cursor_column) == column && int(view.cursor_row) == row
            ink := cell.flags & OWN_FOREGROUND != 0 ? ui.color(cell.foreground) : ctx.style.colors[.TEXT]
            if cell.flags & OWN_BACKGROUND != 0 {
                mu.draw_rect(ctx, at, ui.color(cell.background))
            }
            if cursor {
                mu.draw_rect(ctx, at, ctx.style.colors[.TEXT])
                ink = ctx.style.colors[.WINDOW_BG]
            }
            face: ui.Face
            for flag, mark in FACE_FLAGS {
                if cell.flags & flag != 0 {
                    face += {mark}
                }
            }
            // an underlined blank still draws, so its line shows
            if cell.codepoint > ' ' || .Underline in face {
                bytes, length := utf8.encode_rune(max(cell.codepoint, ' '))
                mu.draw_text(ctx, ui.face_font(face), string(bytes[:length]), {at.x, at.y}, ink)
            }
        }
    }
}

// text in single quotes, for a line a shell runs. Text with a control character, which the
// terminal would take as a key, is refused.
quote :: proc(text: string) -> (quoted: string, ok: bool) {
    for character in text {
        if character < ' ' || character == 0x7f {
            return
        }
    }
    inner, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
    return strings.concatenate({"'", inner, "'"}, context.temp_allocator), true
}
