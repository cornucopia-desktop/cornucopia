// pearuser's Lua: its shipped pearline.lua, its primitives and the Lua overlay tab. The state
// itself is the host's.
package pearuser

import "core:c"
import "core:fmt"
import "core:strings"
import pearline "libs:libpearline/src"
import lua "vendor:lua/5.4"
import "host"
import "text"

PEARLINE :: #load("pearline.lua", string)

lua_start :: proc(pearuser: ^Pearuser) {
    pearuser.name, pearuser.shipped = "pearuser", PEARLINE
    host.lua_start(pearuser, piece_run, words_expand, primitives_open)
}

// The pearuser a Lua state runs for.
pearuser_of :: proc(state: ^lua.State) -> ^Pearuser {
    return container_of(host.host_of(state), Pearuser, "host")
}

// A text tab of the shipped Lua with the user's functions in place: libpearline's overlay. A save
// writes the user's file, never the shipped Lua.
Lua_Overlay :: struct {
    text: text.Text,
}

// Shows the one overlay tab, opening it when none is; a user's file that cannot be cut opens as
// plain text instead.
lua_overlay_open :: proc(pearuser: ^Pearuser) -> (problem: string, ok: bool) {
    for &tab, index in pearuser.tabs {
        if _, is_overlay := tab.body.(Lua_Overlay); is_overlay {
            pearuser.shown = Tab_Index(index)
            return "", true
        }
    }
    if pearline.user_broken_push(pearuser.lua) {
        broken := host.lua_string(pearuser.lua, -1)
        lua.pop(pearuser.lua, 1)
        text_tab_open(pearuser, host.user_lua_path(pearuser))  // its save loads it again
        host.say(pearuser, broken)
        return "", true
    }
    contents, read_problem, read := host.overlay_read(pearuser)
    if !read {
        return read_problem, false
    }
    shown: Lua_Overlay
    text.open_contents(&shown.text, host.user_lua_path(pearuser), contents)
    highlight_start(pearuser, &shown.text)
    tab_add(pearuser, shown)
    return "", true
}

// libpearline's piece_run(text, input): bash -c text in line_folder; gives the output and
// the exit status.
@(private = "file")
piece_run :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    text := host.lua_string(state, 1)
    return waiting_start(pearuser, state, .Piece, text, host.lua_string(state, 2), Shell_Work(strings.clone(text)))
}

// libpearline's words_expand(text): the words bash makes of text.
@(private = "file")
words_expand :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    text := host.lua_string(state, 1)
    script := fmt.tprintf("set -- %s && for word do printf '%%s\\0' \"$word\"; done", text)
    return waiting_start(pearuser, state, .Words, text, "", Shell_Work(strings.clone(script)))
}
