// Runs lines in pearuser over a listing of a folder, with no window: this plays sc2 and the
// desktop's clipboard. Prints each line's status line. A word starting offer: puts the rest on the
// clipboard as another program's text/uri-list; clipboard prints what is on it. drop: a file is
// dropped before the next paste is answered. typing: the command line is typed in from here on.
// press:CHORD presses it, for the binds.
// Usage: helper <folder> <line>...
package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import "libs:libsc2ui/src/sc2"
import forms "../../../vendor/forms/libforms/src"
import mu "../../../vendor/microui"
import pearuser "../../../pearuser/src"
import pearhost "../../../pearuser/src/host"

app: pearuser.Pearuser

main :: proc() {
    memory, _ := virtual.reserve_and_commit(size_of(sc2.Screen))
    screen := (^sc2.Screen)(raw_data(memory))
    state := new(ui.State)
    state.app = &app
    mu.init(&state.ctx)
    app.ctx, app.screen = &state.ctx, screen
    ui.path_set(&app.workspace, os.args[1])
    app.config_path = "pearuser/pearuser.conf"
    pearhost.language_servers_start(&app)
    pearuser.lua_start(&app)
    pearuser.config_read(&app, forms.read_text("no config", ""))
    pearuser.tab_open(&app, os.args[1])

    held: []u8
    copies, requests: u32
    dropped: bool
    for line in os.args[2:] {
        if strings.has_prefix(line, "offer:") {
            held, screen.paste_offered = transmute([]u8)line[len("offer:"):], sc2.DATA_URI_LIST
            continue
        }
        if line == "clipboard" {
            fmt.printf("%q\n", string(held))
            continue
        }
        if line == "drop" {
            dropped = true
            continue
        }
        if line == "typing" {
            app.command_line.typing = true
            continue
        }
        pearhost.message_clear(&app)
        if strings.has_prefix(line, "press:") {
            press(state, line[len("press:"):])
        } else {
            pearhost.line_start(&app, line)
        }
        for {
            if screen.copy_sequence != copies {
                copies = screen.copy_sequence
                held, screen.paste_offered = slice.clone(screen.copy[:screen.copy_length]), screen.copy_data
            }
            if screen.paste_request != requests {
                requests = screen.paste_request
                screen.paste_length = u32(copy(screen.paste[:], held))
                screen.paste_source, screen.paste_data = sc2.PASTE_CLIPBOARD, screen.paste_request_data
                if dropped {
                    screen.paste_source, screen.paste_data = sc2.PASTE_DROP, sc2.DATA_PATHS
                }
                screen.paste_sequence += 1
            }
            ui.clipboard_feed(state)
            pearhost.runs_take(&app)
            pearuser.file_runs_take(&app)
            pearuser.clipboard_files_take(&app)
            if app.files_asked == nil && len(pearhost.slots_used(&app.waiting)) + len(pearhost.slots_used(&app.file_runs)) == 0 {
                break
            }
            time.sleep(5 * time.Millisecond)
        }
        fmt.println(pearhost.message_text(&app))
    }
}

press :: proc(state: ^ui.State, keys: string) {
    chord, _ := ui.chord_read(keys)
    for modifier in chord.modifiers {
        state.ctx.key_down_bits += {ui.MODIFIER_KEYS[modifier]}
    }
    state.input.went_down[chord.scancode] = true
    pearuser.binds_take(&app)
    ui.input_take(&app)
    state.ctx.key_down_bits = {}
}
