package ui

import "core:slice"
import "core:unicode/utf8"
import mu "../../../vendor/microui"
import "sc2"

// sc2's clipboard answers a paste later; microui's textbox asks at once. So ctrl+v sends the
// request and gets nothing, and the answer goes in as typed text when it comes, a chunk a tick,
// since microui types through a 1024-byte buffer. Only pastes asked for here are taken.
Clipboard :: struct {
    requested:      bool,
    paste_sequence: u32,
    pasting:        []u8,  // owned; the part not typed in yet
    typed:          int,
}

PASTE_CHUNK :: 1000

clipboard_open :: proc(state: ^State) {
    state.ctx.textbox_state.set_clipboard = proc(user_data: rawptr, text: string) -> bool {
        clipboard_set((^State)(user_data).app, text)
        return true
    }
    state.ctx.textbox_state.get_clipboard = proc(user_data: rawptr) -> (string, bool) {
        clipboard_request((^State)(user_data).app)
        return "", false
    }
    state.ctx.textbox_state.clipboard_user_data = state
}

// Asks for the clipboard's text, which comes in later as typed text; false when it holds none.
clipboard_request :: proc(app: ^App) -> (asked: bool) {
    screen := app.screen
    if screen.paste_offered & sc2.DATA_TEXT == 0 {
        return false
    }
    screen.paste_request_data = sc2.DATA_TEXT
    screen.paste_request += 1
    container_of(app.ctx, State, "ctx").clipboard.requested = true
    return true
}

// Offers text on the clipboard.
clipboard_set :: proc(app: ^App, text: string) {
    screen := app.screen
    screen.copy_length = u32(copy(screen.copy[:], text))
    screen.copy_data = sc2.DATA_TEXT
    screen.copy_sequence += 1
}

// Takes an answered paste, and types the next chunk of one in progress.
clipboard_feed :: proc(state: ^State) {
    clipboard, screen := &state.clipboard, state.app.screen
    if screen.paste_sequence != clipboard.paste_sequence {
        clipboard.paste_sequence = screen.paste_sequence
        if clipboard.requested && screen.paste_source == sc2.PASTE_CLIPBOARD && screen.paste_data == sc2.DATA_TEXT {
            delete(clipboard.pasting)
            clipboard.pasting = slice.clone(screen.paste[:screen.paste_length])
            clipboard.typed = 0
        }
        clipboard.requested = false
    }
    rest := clipboard.pasting[clipboard.typed:]
    if len(rest) == 0 {
        return
    }
    end := min(len(rest), PASTE_CHUNK)
    for end < len(rest) && !utf8.rune_start(rest[end]) {
        end -= 1
    }
    mu.input_text(&state.ctx, string(rest[:end]))
    clipboard.typed += end
}
