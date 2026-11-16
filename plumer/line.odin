package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:unicode/utf8"
import "../vendor/uni"

PROMPT :: "> "

Editor :: struct {
    text:    [dynamic]rune,
    cursor:  int,
    history: [dynamic]string,
    recall:  int, // the history entry shown; len(history) for the line being typed
    draft:   string, // the line being typed, kept while history is shown
    pending: [dynamic]u8, // an escape or UTF-8 sequence cut by a read
    shown:   bool,
    cooked:  posix.termios,
    raw:     posix.termios,
}

editor: Editor

terminal_open :: proc() -> bool {
    if !posix.isatty(posix.STDIN_FILENO) || posix.tcgetattr(posix.STDIN_FILENO, &editor.cooked) != .OK {
        return false
    }
    editor.raw = editor.cooked
    editor.raw.c_iflag -= {.ICRNL, .IXON}
    editor.raw.c_lflag -= {.ECHO, .ICANON, .ISIG, .IEXTEN}
    editor.raw.c_cc[.VMIN] = 1
    editor.raw.c_cc[.VTIME] = 0
    // SIGTTOU: taking the tty back from a job's group. SIGTSTP: no job control.
    posix.signal(.SIGTTOU, auto_cast posix.SIG_IGN)
    posix.signal(.SIGTSTP, auto_cast posix.SIG_IGN)
    posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
    terminal_raw()
    return true
}

terminal_raw :: proc() {
    posix.tcsetattr(posix.STDIN_FILENO, .TCSADRAIN, &editor.raw)
}

terminal_cooked :: proc() {
    posix.tcsetattr(posix.STDIN_FILENO, .TCSADRAIN, &editor.cooked)
}

terminal_write :: proc(text: string) {
    os.write_string(os.stdout, text)
}

@(private = "file")
terminal_width :: proc() -> int {
    size: struct {
        rows, columns, width, height: u16,
    }
    linux.ioctl(linux.STDIN_FILENO, linux.TIOCGWINSZ, uintptr(&size))
    return size.columns > 0 ? int(size.columns) : 80
}

prompt_text :: proc() -> string {
    if len(chain.queue) > 0 {
        return fmt.tprintf("[%d] %s", len(chain.queue), PROMPT)
    }
    return PROMPT
}

// The partial line, scrolled sideways to keep the cursor on screen. Not while a job owns the tty.
// Measured in cells: a wide character takes two, a combining mark none.
line_draw :: proc() {
    if job.handle >= 0 {
        return
    }
    prompt := prompt_text()
    room := max(terminal_width() - len(prompt) - 1, 1)
    start := editor.cursor
    column := 0
    for start > 0 && column + uni.rune_width(editor.text[start - 1]) <= room {
        column += uni.rune_width(editor.text[start - 1])
        start -= 1
    }
    finish := start
    for shown := 0; finish < len(editor.text) && shown + uni.rune_width(editor.text[finish]) <= room; finish += 1 {
        shown += uni.rune_width(editor.text[finish])
    }
    column += len(prompt)
    terminal_write(fmt.tprintf("\r%s%s\x1b[K\r", prompt, utf8.runes_to_string(editor.text[start:finish], context.temp_allocator)))
    if column > 0 {
        terminal_write(fmt.tprintf("\x1b[%dC", column))
    }
    editor.shown = true
}

line_hide :: proc() {
    if editor.shown {
        terminal_write("\r\x1b[K")
        editor.shown = false
    }
}

// A line printed above the partial one, which is then redrawn.
line_say :: proc(text: string) {
    line_hide()
    terminal_write(fmt.tprintf("%s\n", text))
    line_draw()
}

// After a job wrote to the tty: a last line with no newline keeps a mark and is not drawn over.
line_fresh :: proc() {
    terminal_write(fmt.tprintf("\x1b[7m%%\x1b[0m%*s\r\x1b[K", terminal_width() - 1, ""))
}

line_input :: proc() {
    chunk: [4096]u8
    count := posix.read(posix.STDIN_FILENO, &chunk[0], len(chunk))
    if count <= 0 {
        os.exit(0) // the terminal is gone
    }
    append(&editor.pending, ..chunk[:count])
    used := 0
    for used < len(editor.pending) {
        taken := line_key(editor.pending[used:])
        if taken == 0 {
            break
        }
        used += taken
    }
    remove_range(&editor.pending, 0, used)
    line_draw()
}

// Handles the key at the start of keys; the bytes it took, 0 when the sequence is cut short.
@(private = "file")
line_key :: proc(keys: []u8) -> int {
    switch {
    case keys[0] == 0x1b:
        return line_escape(keys)
    case keys[0] < 0x20 || keys[0] == 0x7f:
        line_control(keys[0])
        return 1
    }
    if !utf8.full_rune(keys) {
        return 0
    }
    character, size := utf8.decode_rune(keys)
    inject_at(&editor.text, editor.cursor, character)
    editor.cursor += 1
    return size
}

@(private = "file")
line_escape :: proc(keys: []u8) -> int {
    if len(keys) == 1 {
        return 1 // the escape key itself
    }
    if keys[1] != '[' && keys[1] != 'O' {
        return 2 // alt+key: not bound
    }
    for index in 2 ..< len(keys) {
        if keys[index] >= 0x40 && keys[index] <= 0x7e {
            line_sequence(string(keys[1:index + 1]))
            return index + 1
        }
    }
    return 0
}

@(private = "file")
line_sequence :: proc(sequence: string) {
    switch sequence {
    case "[A", "OA":
        history_move(-1)
    case "[B", "OB":
        history_move(1)
    case "[C", "OC":
        cursor_move(1)
    case "[D", "OD":
        cursor_move(-1)
    case "[H", "OH", "[1~", "[7~":
        editor.cursor = 0
    case "[F", "OF", "[4~", "[8~":
        editor.cursor = len(editor.text)
    case "[3~":
        if editor.cursor < len(editor.text) {
            ordered_remove(&editor.text, editor.cursor)
        }
    }
}

@(private = "file")
line_control :: proc(key: u8) {
    switch key {
    case 0x01: // ctrl+a
        editor.cursor = 0
    case 0x02: // ctrl+b
        cursor_move(-1)
    case 0x03: // ctrl+c
        line_interrupt()
    case 0x04: // ctrl+d
        line_sequence("[3~")
    case 0x05: // ctrl+e
        editor.cursor = len(editor.text)
    case 0x06: // ctrl+f
        cursor_move(1)
    case 0x08, 0x7f: // backspace
        if editor.cursor > 0 {
            editor.cursor -= 1
            ordered_remove(&editor.text, editor.cursor)
        }
    case 0x0b: // ctrl+k
        resize(&editor.text, editor.cursor)
    case 0x0c: // ctrl+l
        terminal_write("\x1b[H\x1b[2J")
    case 0x0d, 0x0a: // enter
        line_enter()
    case 0x0e: // ctrl+n
        history_move(1)
    case 0x10: // ctrl+p
        history_move(-1)
    case 0x15: // ctrl+u
        remove_range(&editor.text, 0, editor.cursor)
        editor.cursor = 0
    case 0x17: // ctrl+w
        start := editor.cursor
        for start > 0 && editor.text[start - 1] == ' ' {
            start -= 1
        }
        for start > 0 && editor.text[start - 1] != ' ' {
            start -= 1
        }
        remove_range(&editor.text, start, editor.cursor)
        editor.cursor = start
    }
}

// One character along, a combining mark kept with the one before it.
@(private = "file")
cursor_move :: proc(direction: int) {
    editor.cursor = clamp(editor.cursor + direction, 0, len(editor.text))
    for editor.cursor > 0 && editor.cursor < len(editor.text) && uni.rune_width(editor.text[editor.cursor]) == 0 {
        editor.cursor = clamp(editor.cursor + direction, 0, len(editor.text))
    }
}

@(private = "file")
line_enter :: proc() {
    text := utf8.runes_to_string(editor.text[:])
    clear(&editor.text)
    editor.cursor = 0
    if strings.trim_space(text) == "" {
        line_say(PROMPT)
        delete(text)
        return
    }
    if len(editor.history) == 0 || editor.history[len(editor.history) - 1] != text {
        append(&editor.history, strings.clone(text))
    }
    editor.recall = len(editor.history)
    line_queue(text)
}

// ctrl+c: the partial line goes, and a chain waiting on oranger is dropped.
@(private = "file")
line_interrupt :: proc() {
    line_say(fmt.tprintf("%s%s^C", PROMPT, utf8.runes_to_string(editor.text[:], context.temp_allocator)))
    clear(&editor.text)
    editor.cursor = 0
    if chain_drop() {
        pump()
    }
}

@(private = "file")
history_move :: proc(direction: int) {
    target := clamp(editor.recall + direction, 0, len(editor.history))
    if target == editor.recall {
        return
    }
    if editor.recall == len(editor.history) {
        delete(editor.draft)
        editor.draft = utf8.runes_to_string(editor.text[:])
    }
    editor.recall = target
    shown := target == len(editor.history) ? editor.draft : editor.history[target]
    clear(&editor.text)
    for character in shown {
        append(&editor.text, character)
    }
    editor.cursor = len(editor.text)
}
