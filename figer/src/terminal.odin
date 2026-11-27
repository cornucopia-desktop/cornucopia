// The terminal: libghostty-vt in the area, swapped with the home. terminal.c holds the pty and
// the vt; this file sends it keys and draws its cells.
package figer

import "core:strings"
import "core:unicode/utf8"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

foreign import terminal_library {"../build/libterminal.a", "../vendor/ghostty/zig-out/lib/libghostty-vt.a"}

Terminal_Handle :: struct {}

TERMINAL_OWN_FOREGROUND :: 1 << 0
TERMINAL_OWN_BACKGROUND :: 1 << 1
TERMINAL_WIDE :: 1 << 2
TERMINAL_SPACER :: 1 << 3
TERMINAL_BOLD :: 1 << 4
TERMINAL_ITALIC :: 1 << 5
TERMINAL_UNDERLINE :: 1 << 6

Terminal_Cell :: struct {
    codepoint:              rune,
    foreground, background: u32,
    flags:                  u32,
}

Terminal_View :: struct {
    cells:                     [^]Terminal_Cell,
    cursor_column, cursor_row: u16,
    cursor_shown:              bool,
}

@(default_calling_convention = "c")
foreign terminal_library {
    terminal_open :: proc(columns, rows: u16) -> ^Terminal_Handle ---
    terminal_wait :: proc(handle: ^Terminal_Handle) -> bool ---
    terminal_send :: proc(handle: ^Terminal_Handle, bytes: [^]u8, length: uint) ---
    terminal_resize :: proc(handle: ^Terminal_Handle, columns, rows: u16) ---
    terminal_theme_set :: proc(handle: ^Terminal_Handle, base16: ^[16]u32) ---
    terminal_view_take :: proc(handle: ^Terminal_Handle, view: ^Terminal_View) ---
}

// Opened on the first swap or run, and kept while figer runs.
Terminal :: struct {
    handle:        ^Terminal_Handle,
    columns, rows: u16,
    cells:         []Terminal_Cell,
    base16:        [16]u32,  // as last given to the vt
}

terminal: Terminal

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

// The shell, sized to the area and in the theme's colors; false when it cannot start.
terminal_ready :: proc(figer: ^Figer) -> bool {
    columns, rows := u16(figer.screen.columns), u16(area_rows(figer))
    base16 := ui.palette(figer)
    if terminal.handle == nil {
        terminal.handle = terminal_open(columns, rows)
        if terminal.handle == nil {
            say(figer, "the terminal cannot start a shell")
            return false
        }
        terminal_theme_set(terminal.handle, &base16)
        terminal.base16 = base16
        ui.reader_start(terminal.handle, proc(handle: ^Terminal_Handle) -> bool { return terminal_wait(handle) })
    } else if columns != terminal.columns || rows != terminal.rows {
        terminal_resize(terminal.handle, columns, rows)
    }
    if base16 != terminal.base16 {
        terminal_theme_set(terminal.handle, &base16)
        terminal.base16 = base16
    }
    if columns != terminal.columns || rows != terminal.rows {
        delete(terminal.cells)
        terminal.cells = make([]Terminal_Cell, int(columns) * int(rows))
        terminal.columns, terminal.rows = columns, rows
    }
    return true
}

// Tab stays figer's swap key, so the shell never gets it.
terminal_draw :: proc(figer: ^Figer) {
    if !terminal_ready(figer) {
        return
    }
    keys := strings.builder_make(context.temp_allocator)
    for codepoint in ui.text_typed(figer) {
        switch codepoint {
        case '\t':
        case 0x08:
            strings.write_byte(&keys, 0x7f)
        case:
            strings.write_rune(&keys, codepoint)
        }
    }
    presses := ui.navigation_presses(figer)
    for sequence, key in NAVIGATION_SEQUENCES {
        for _ in 0 ..< presses[key] {
            strings.write_string(&keys, sequence)
        }
    }
    if strings.builder_len(keys) > 0 {
        terminal_send(terminal.handle, raw_data(keys.buf), uint(len(keys.buf)))
    }

    view := Terminal_View{cells = raw_data(terminal.cells)}
    terminal_view_take(terminal.handle, &view)
    ctx := figer.ctx
    area := mu.layout_next(ctx)
    for row in 0 ..< int(terminal.rows) {
        cells := terminal.cells[row * int(terminal.columns):][:terminal.columns]
        for &cell, column in cells {
            if cell.flags & TERMINAL_SPACER != 0 {
                continue
            }
            at := mu.Rect{area.x + i32(column), area.y + i32(row), cell.flags & TERMINAL_WIDE != 0 ? 2 : 1, 1}
            cursor := view.cursor_shown && int(view.cursor_column) == column && int(view.cursor_row) == row
            ink := cell.flags & TERMINAL_OWN_FOREGROUND != 0 ? ui.color(cell.foreground) : ctx.style.colors[.TEXT]
            if cell.flags & TERMINAL_OWN_BACKGROUND != 0 {
                mu.draw_rect(ctx, at, ui.color(cell.background))
            }
            if cursor {
                mu.draw_rect(ctx, at, ctx.style.colors[.TEXT])
                ink = ctx.style.colors[.WINDOW_BG]
            }
            face: ui.Face
            if cell.flags & TERMINAL_BOLD != 0 {
                face += {.Bold}
            }
            if cell.flags & TERMINAL_ITALIC != 0 {
                face += {.Italic}
            }
            if cell.flags & TERMINAL_UNDERLINE != 0 {
                face += {.Underline}
            }
            // an underlined blank still draws, so its line shows
            if cell.codepoint > ' ' || .Underline in face {
                bytes, length := utf8.encode_rune(max(cell.codepoint, ' '))
                mu.draw_text(ctx, ui.face_font(face), string(bytes[:length]), {at.x, at.y}, ink)
            }
        }
    }
}

// The command goes to the shell, and the terminal shows.
// text in single quotes, for a line run types. Text with a control character, which the
// terminal would take as a key, is refused.
terminal_quote :: proc(text: string) -> (quoted: string, ok: bool) {
    for character in text {
        if character < ' ' || character == 0x7f {
            return
        }
    }
    inner, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
    return strings.concatenate({"'", inner, "'"}, context.temp_allocator), true
}

run :: proc(figer: ^Figer, command: string) {
    if !terminal_ready(figer) {
        return
    }
    line := strings.concatenate({command, "\r"}, context.temp_allocator)
    terminal_send(terminal.handle, raw_data(line), uint(len(line)))
    figer.area = .Terminal
}
