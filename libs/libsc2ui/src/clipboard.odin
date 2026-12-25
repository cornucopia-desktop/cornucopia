package ui

import "core:slice"
import "core:unicode/utf8"
import mu "../../../vendor/microui"
import "sc2"

// sc2's clipboard answers a paste later; microui's textbox asks at once. So ctrl+v sends the
// request and gets nothing, and the answer goes in as typed text when it comes, a chunk a tick,
// since microui types through a 1024-byte buffer. Only pastes asked for here are taken.
Clipboard :: struct {
    requested:      u8,  // the sc2.DATA_ bit asked for; 0 for none
    paths_answered: bool,  // until clipboard_paths_take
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
    return data_request(app, sc2.DATA_TEXT)
}

// Asks for the clipboard's files, which clipboard_paths_take gives later; false when it holds none.
clipboard_paths_request :: proc(app: ^App) -> (asked: bool) {
    return data_request(app, sc2.DATA_URI_LIST)
}

// The local files asked for, in the frame their answer came; none when the paste failed.
// Temp-allocated.
clipboard_paths_take :: proc(app: ^App) -> (paths: []string, answered: bool) {
    clipboard, screen := &container_of(app.ctx, State, "ctx").clipboard, app.screen
    if !clipboard.paths_answered {
        return
    }
    clipboard.paths_answered = false
    if !clipboard_answered(screen, sc2.DATA_URI_LIST) {
        return nil, true  // a drop came first
    }
    return uri_list_read(string(screen.paste[:screen.paste_length])), true
}

@(private = "file")
data_request :: proc(app: ^App, data: u8) -> (asked: bool) {
    screen := app.screen
    if screen.paste_offered & data == 0 {
        return false
    }
    screen.paste_request_data = data
    screen.paste_request += 1
    container_of(app.ctx, State, "ctx").clipboard.requested = data
    return true
}

// Whether the newest paste is the clipboard's data, not a drop.
@(private = "file")
clipboard_answered :: proc(screen: ^sc2.Screen, data: u8) -> bool {
    return screen.paste_source == sc2.PASTE_CLIPBOARD && screen.paste_data == data
}

// Offers text on the clipboard.
clipboard_set :: proc(app: ^App, text: string) {
    data_offer(app, text, sc2.DATA_TEXT)
}

// Offers files on the clipboard, each path absolute.
clipboard_paths_set :: proc(app: ^App, paths: []string) {
    data_offer(app, uri_list_write(paths), sc2.DATA_URI_LIST)
}

@(private = "file")
data_offer :: proc(app: ^App, bytes: string, data: u8) {
    screen := app.screen
    screen.copy_length = u32(copy(screen.copy[:], bytes))
    screen.copy_data = data
    screen.copy_sequence += 1
}

// Takes an answered paste, and types the next chunk of one in progress.
clipboard_feed :: proc(state: ^State) {
    clipboard, screen := &state.clipboard, state.app.screen
    if screen.paste_sequence != clipboard.paste_sequence {
        clipboard.paste_sequence = screen.paste_sequence
        clipboard.paths_answered = clipboard.requested == sc2.DATA_URI_LIST
        if clipboard.requested == sc2.DATA_TEXT && clipboard_answered(screen, sc2.DATA_TEXT) {
            delete(clipboard.pasting)
            clipboard.pasting = slice.clone(screen.paste[:screen.paste_length])
            clipboard.typed = 0
        }
        clipboard.requested = 0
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
