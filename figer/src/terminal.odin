// The terminal: libterminal's shell in the area, swapped with the home.
package figer

import "core:strings"
import terminal "libs:libterminal/src"
import mu "../../vendor/microui"

// Opened on the first swap or run, and kept while figer runs.
shell := terminal.Terminal{folder = "."}

// The shell, sized to the area; false when it cannot start.
terminal_ready :: proc(figer: ^Figer) -> bool {
    if !terminal.ready(&shell, figer, u16(figer.screen.columns), u16(area_rows(figer))) {
        say(figer, "the terminal cannot start a shell")
        return false
    }
    return true
}

// Tab stays figer's swap key, so the shell never gets it.
terminal_draw :: proc(figer: ^Figer) {
    if !terminal_ready(figer) {
        return
    }
    keys, _ := strings.remove_all(terminal.keys(&shell, figer), "\t", context.temp_allocator)
    terminal.send_keys(&shell, figer, keys)
    if bytes, arrived := terminal.pasted(&shell, figer); arrived {
        if !terminal.paste(&shell, bytes) {
            say(figer, "not pasted: it holds a line end, so it would run as typed")
        }
        delete(bytes)
    }
    terminal.draw(&shell, figer, mu.layout_next(figer.ctx))
}

// The command goes to the shell, and the terminal shows.
run :: proc(figer: ^Figer, command: string) {
    if !terminal_ready(figer) {
        return
    }
    terminal.send(&shell, strings.concatenate({command, "\r"}, context.temp_allocator))
    figer.area = .Terminal
}
