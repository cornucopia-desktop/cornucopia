// The binding for terminal.h, and what figer and pearuser share around it: the keys a shell
// gets and the cells drawn.
package libterminal

import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import "libs:libsc2ui/src/sc2"
import mu "../../../vendor/microui"

foreign import terminal_library {"../build/libterminal.a", "../vendor/ghostty/zig-out/lib/libghostty-vt.a"}

Handle :: struct {}

Key :: enum u32 {
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    Page_Up,
    Page_Down,
    Enter,
    Tab,
    Escape,
    Backspace,
    Delete,
}

Modifier :: enum u16 {
    Shift,
    Ctrl,
    Alt,
}

Modifiers :: bit_set[Modifier; u16]

Mouse_Action :: enum u32 {
    Press,
    Release,
    Motion,
}

Button :: enum u32 {
    None,  // a motion with no button held
    Left,
    Middle,
    Right,
}

OWN_FOREGROUND :: 1 << 0
OWN_BACKGROUND :: 1 << 1
WIDE :: 1 << 2
SPACER :: 1 << 3
BOLD :: 1 << 4
ITALIC :: 1 << 5
UNDERLINE :: 1 << 6
SELECTED :: 1 << 7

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
    @(link_name = "terminal_wheel")
    wheel_at :: proc(handle: ^Handle, lines: i32, column, row: u16) ---
    key_encode :: proc(handle: ^Handle, key: Key, modifiers: Modifiers, bytes: [^]u8, size: uint) -> uint ---
    mouse_tracked :: proc(handle: ^Handle) -> bool ---
    mouse_report :: proc(handle: ^Handle, action: Mouse_Action, button: Button, modifiers: Modifiers, column, row: u16) ---
    select_press :: proc(handle: ^Handle, column, row: u16) ---
    select_drag :: proc(handle: ^Handle, column, row: u16) ---
    select_release :: proc(handle: ^Handle, column, row: u16) ---
    selection_text :: proc(handle: ^Handle, text: ^[^]u8, length: ^uint) -> bool ---
    text_free :: proc(text: [^]u8, length: uint) ---
    @(link_name = "terminal_paste")
    paste_bytes :: proc(handle: ^Handle, bytes: [^]u8, length: uint) -> bool ---
    @(link_name = "terminal_paste_unsafe")
    paste_unsafe_bytes :: proc(handle: ^Handle, bytes: [^]u8, length: uint) ---
    @(link_name = "terminal_folder")
    folder_read :: proc(handle: ^Handle, path: [^]u8, size: uint) ---
    ended :: proc(handle: ^Handle) -> bool ---
    busy :: proc(handle: ^Handle) -> bool ---
    theme_set :: proc(handle: ^Handle, base16: ^[16]u32) ---
    view_take :: proc(handle: ^Handle, view: ^View) ---
}

Terminal :: struct {
    folder:         ui.Path,  // where the shell starts, empty for the current folder; set before the first ready
    handle:         ^Handle,
    columns, rows:  u16,
    cells:          []Cell,
    base16:         [16]u32,  // as last given to the vt
    selecting:      bool,  // the left button went down over the screen and is held
    reported:       bit_set[mu.Mouse],  // buttons pressed for the program, until it is told they are let go
    paste_asked:    bool,  // PASTE_CHORD asked for the clipboard; its answer is this terminal's
    paste_sequence: u32,  // the screen's, as last looked at
}

PASTE_CHORD :: ui.Chord{{.Ctrl, .Shift}, 47}  // ctrl+shift+v

// The keys a navigation press is; enter, space, escape and tab come as text.
NAVIGATION_KEYS := [?]struct {
    navigation: ui.Navigation,
    key:        Key,
}{
    {.UP, .Up}, {.DOWN, .Down}, {.LEFT, .Left}, {.RIGHT, .Right},
    {.HOME, .Home}, {.END, .End}, {.PAGE_UP, .Page_Up}, {.PAGE_DOWN, .Page_Down},
}

// The keys typed text holds as control codes, by evdev scancode; the rest of the text goes as typed.
TEXT_KEYS := [?]struct {
    codepoint: rune,
    key:       Key,
    scancode:  int,
}{{0x0d, .Enter, 28}, {0x09, .Tab, 15}, {0x1b, .Escape, 1}, {0x08, .Backspace, 14}, {0x7f, .Delete, 111}}

MODIFIER_KEYS := [Modifier]mu.Key {
    .Shift = .SHIFT,
    .Ctrl  = .CTRL,
    .Alt   = .ALT,
}

BUTTONS := [?]struct {
    mouse:  mu.Mouse,
    button: Button,
}{{.LEFT, .Left}, {.MIDDLE, .Middle}, {.RIGHT, .Right}}

// Starts the shell the first time, then keeps it at this size and in the theme's colors; false
// when no shell starts.
ready :: proc(terminal: ^Terminal, app: ^ui.App, columns, rows: u16) -> bool {
    base16 := ui.palette(app)
    if terminal.handle == nil {
        folder := terminal.folder.length > 0 ? ui.path_string(&terminal.folder) : "."
        terminal.handle = open(columns, rows, strings.clone_to_cstring(folder, context.temp_allocator))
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

// The bytes this tick's keys make, as terminal's program takes them; page up and down with shift
// are send_keys'. Temp-allocated.
keys :: proc(terminal: ^Terminal, app: ^ui.App) -> string {
    made := strings.builder_make(context.temp_allocator)
    held := modifiers_held(app.ctx)
    pasting := ui.chord_presses(app, PASTE_CHORD) > 0
    text: for codepoint in ui.text_typed(app) {
        if codepoint == 0x16 && pasting {
            continue  // ctrl+v's code, which PASTE_CHORD types too
        }
        for entry in TEXT_KEYS {
            // ctrl+m, ctrl+[ and the like type these codes too; with ctrl held, only the key itself is it
            if entry.codepoint == codepoint && (.Ctrl not_in held || ui.key_went_down(app, entry.scancode)) {
                key_write(&made, terminal, entry.key, held)
                continue text
            }
        }
        strings.write_rune(&made, codepoint)
    }
    presses := ui.navigation_presses(app)
    if .Shift in held {
        presses[.PAGE_UP], presses[.PAGE_DOWN] = 0, 0
    }
    for entry in NAVIGATION_KEYS {
        for _ in 0 ..< presses[entry.navigation] {
            key_write(&made, terminal, entry.key, held)
        }
    }
    return strings.to_string(made)
}

@(private = "file")
key_write :: proc(made: ^strings.Builder, terminal: ^Terminal, key: Key, modifiers: Modifiers) {
    bytes: [64]u8
    written := key_encode(terminal.handle, key, modifiers, raw_data(bytes[:]), len(bytes))
    strings.write_bytes(made, bytes[:written])
}

@(private = "file")
modifiers_held :: proc(ctx: ^mu.Context) -> (held: Modifiers) {
    for key, modifier in MODIFIER_KEYS {
        if key in ctx.key_down_bits {
            held += {modifier}
        }
    }
    return
}

// keys, as made by keys and kept by the app, to the shell; shift with page up or down moves the
// view a screen through the history, and PASTE_CHORD asks for the clipboard; see pasted.
send_keys :: proc(terminal: ^Terminal, app: ^ui.App, keys: string) {
    send(terminal, keys)
    if ui.chord_presses(app, PASTE_CHORD) > 0 && ui.clipboard_request(app) {
        terminal.paste_asked, terminal.paste_sequence = true, app.screen.paste_sequence
    }
    if .SHIFT not_in app.ctx.key_down_bits {
        return
    }
    presses := ui.navigation_presses(app)
    pages := presses[.PAGE_DOWN] - presses[.PAGE_UP]
    if pages != 0 {
        scroll(terminal.handle, i32(pages * int(terminal.rows)))
    }
}

// The wheel over area, three lines a notch, to the program or through the history; see terminal_wheel.
@(private = "file")
wheel :: proc(terminal: ^Terminal, app: ^ui.App, area: mu.Rect) {
    ctx := app.ctx
    if !mu.mouse_over(ctx, area) {
        return
    }
    lines := int(ctx.scroll_delta.y) * 3 / 8
    ctx.scroll_delta.y = 0
    if lines != 0 {
        wheel_at(terminal.handle, i32(lines), u16(ctx.mouse_pos.x - area.x), u16(ctx.mouse_pos.y - area.y))
    }
}

// The left button over area selects, unless the program takes the mouse and shift is up: then the
// buttons, and the mouse's moves, are the program's until let go. A drag off the screen holds at its
// edge. The release copies the selection.
@(private = "file")
mouse :: proc(terminal: ^Terminal, app: ^ui.App, area: mu.Rect) {
    ctx := app.ctx
    column := u16(clamp(ctx.mouse_pos.x - area.x, 0, area.w - 1))
    row := u16(clamp(ctx.mouse_pos.y - area.y, 0, area.h - 1))
    held := modifiers_held(ctx)
    over := mu.mouse_over(ctx, area)
    acted := ctx.mouse_delta != {} || ctx.mouse_pressed_bits != {}
    programs := acted && over && .Shift not_in held && mouse_tracked(terminal.handle)
    for entry in BUTTONS {
        if entry.mouse not_in ctx.mouse_pressed_bits || !over {
            continue
        }
        if programs {
            mouse_report(terminal.handle, .Press, entry.button, held, column, row)
            terminal.reported += {entry.mouse}
        } else if entry.mouse == .LEFT {
            terminal.selecting = true
            select_press(terminal.handle, column, row)
        }
    }
    if ctx.mouse_delta != {} {
        if terminal.selecting {
            select_drag(terminal.handle, column, row)
        } else if programs || terminal.reported != {} {
            mouse_report(terminal.handle, .Motion, button_held(terminal), held, column, row)
        }
    }
    for entry in BUTTONS {
        if entry.mouse in terminal.reported && entry.mouse not_in ctx.mouse_down_bits {
            mouse_report(terminal.handle, .Release, entry.button, held, column, row)
            terminal.reported -= {entry.mouse}
        }
    }
    if terminal.selecting && .LEFT not_in ctx.mouse_down_bits {
        select_release(terminal.handle, column, row)
        terminal.selecting = false
        text: [^]u8
        length: uint
        if selection_text(terminal.handle, &text, &length) {
            ui.clipboard_set(app, string(text[:length]))
            text_free(text, length)
        }
    }
}

// The first button the program was given and that is still down.
@(private = "file")
button_held :: proc(terminal: ^Terminal) -> Button {
    for entry in BUTTONS {
        if entry.mouse in terminal.reported {
            return entry.button
        }
    }
    return .None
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

// The clipboard's text, once the ask send_keys made is answered; the caller's, for paste.
pasted :: proc(terminal: ^Terminal, app: ^ui.App) -> (bytes: []u8, ok: bool) {
    screen := app.screen
    if !terminal.paste_asked || screen.paste_sequence == terminal.paste_sequence {
        return
    }
    terminal.paste_sequence = screen.paste_sequence
    if screen.paste_source != sc2.PASTE_CLIPBOARD || screen.paste_data != sc2.DATA_TEXT {
        return  // a drop came first
    }
    terminal.paste_asked = false
    return slice.clone(screen.paste[:screen.paste_length]), true
}

// bytes as a paste; see terminal_paste. false, with nothing sent, when they would run as typed.
paste :: proc(terminal: ^Terminal, bytes: []u8) -> bool {
    return paste_bytes(terminal.handle, raw_data(bytes), len(bytes))
}

// bytes as a paste, though they would run as typed.
paste_unsafe :: proc(terminal: ^Terminal, bytes: []u8) {
    paste_unsafe_bytes(terminal.handle, raw_data(bytes), len(bytes))
}

// bytes on the screen in place of the prompt's line, and the prompt drawn again below.
print :: proc(terminal: ^Terminal, bytes: string) {
    print_bytes(terminal.handle, raw_data(bytes), uint(len(bytes)))
}

// How a cell is drawn. Cells painted alike draw as one run.
Paint :: struct {
    background: mu.Color,
    painted:    bool,  // else the window's background shows
    ink:        mu.Color,
    face:       ui.Face,
}

// The wheel and the buttons over area, then the screen as it stands, from area's top left: a rect per run of one
// background, a text per run of one ink and face, since microui's command list holds far fewer
// commands than a screen has cells. A wide cell is a run of its own, so the grid holds whatever
// width its font gives it.
draw :: proc(terminal: ^Terminal, app: ^ui.App, area: mu.Rect) {
    wheel(terminal, app, area)
    mouse(terminal, app, area)
    view := View{cells = raw_data(terminal.cells)}
    view_take(terminal.handle, &view)
    ctx := app.ctx
    paints := make([]Paint, terminal.columns, context.temp_allocator)
    for row in 0 ..< int(terminal.rows) {
        cells := terminal.cells[row * int(terminal.columns):][:terminal.columns]
        y := area.y + i32(row)
        for cell, column in cells {
            cursor := view.cursor_shown && int(view.cursor_column) == column && int(view.cursor_row) == row
            // a wide cell's spacer is painted as the wide cell is; a spacer at a row's end, left by a
            // wide cell that wrapped, is its own
            after_wide := column > 0 && cells[column - 1].flags & WIDE != 0
            paints[column] = after_wide ? paints[column - 1] : paint_of(ctx, cell, cursor)
        }
        for start := 0; start < len(cells); {
            end := start + 1
            for end < len(cells) && paints[end].painted == paints[start].painted && paints[end].background == paints[start].background {
                end += 1
            }
            if paints[start].painted {
                mu.draw_rect(ctx, {area.x + i32(start), y, i32(end - start), 1}, paints[start].background)
            }
            start = end
        }
        for start := 0; start < len(cells); {
            if cells[start].flags & SPACER != 0 {
                start += 1
                continue
            }
            end := start + 1
            if cells[start].flags & WIDE == 0 {
                for end < len(cells) && cells[end].flags & (WIDE | SPACER) == 0 && paints[end] == paints[start] {
                    end += 1
                }
            }
            run_draw(ctx, cells[start:end], {area.x + i32(start), y}, paints[start])
            start = end
        }
    }
}

@(private = "file")
paint_of :: proc(ctx: ^mu.Context, cell: Cell, cursor: bool) -> Paint {
    paint := Paint {
        background = ui.color(cell.background),
        painted    = cell.flags & OWN_BACKGROUND != 0,
        ink        = cell.flags & OWN_FOREGROUND != 0 ? ui.color(cell.foreground) : ctx.style.colors[.TEXT],
    }
    if cell.flags & SELECTED != 0 {
        paint.background, paint.painted = ctx.style.colors[.SELECTION_BG], true
    }
    if cursor {
        paint.background, paint.painted, paint.ink = ctx.style.colors[.TEXT], true, ctx.style.colors[.WINDOW_BG]
    }
    for flag, mark in FACE_FLAGS {
        if cell.flags & flag != 0 {
            paint.face += {mark}
        }
    }
    return paint
}

// One run's text, blanks as spaces. Trailing blanks are dropped, unless underlined so the line shows.
@(private = "file")
run_draw :: proc(ctx: ^mu.Context, cells: []Cell, at: mu.Vec2, paint: Paint) {
    run := strings.builder_make(context.temp_allocator)
    for cell in cells {
        strings.write_rune(&run, max(cell.codepoint, ' '))
    }
    text := strings.to_string(run)
    if .Underline not_in paint.face {
        text = strings.trim_right(text, " ")
    }
    if len(text) > 0 {
        mu.draw_text(ctx, ui.face_font(paint.face), text, at, paint.ink)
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
