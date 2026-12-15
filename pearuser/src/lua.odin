// pearuser's Lua: its shipped pearline.lua, its primitives and the Lua overlay tab. The state
// itself is the host's.
package pearuser

import pearline "libs:libpearline/src"
import lua "vendor:lua/5.4"
import "host"
import "text"

PEARLINE :: #load("pearline.lua", string)

lua_start :: proc(pearuser: ^Pearuser) {
    pearuser.name, pearuser.shipped, pearuser.hooks = "pearuser", PEARLINE, HOOKS
    host.lua_start(pearuser, primitives_open)
}

// The pearuser a Lua state runs for.
pearuser_of :: proc(state: ^lua.State) -> ^Pearuser {
    return pearuser_from(host.host_of(state))
}

pearuser_from :: proc(host: ^host.Host) -> ^Pearuser {
    return container_of(host, Pearuser, "shared")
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
    host.highlight_start(pearuser, &shown.text)
    tab_add(pearuser, shown)
    return "", true
}
