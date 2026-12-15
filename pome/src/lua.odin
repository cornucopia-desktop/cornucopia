// pome's Lua: its shipped pearline.lua, its primitives and its answers to the host's hooks. The
// state itself is the host's. Its one text is number 1.
package pome

import "core:c"
import "core:os"
import lua "vendor:lua/5.4"
import ui "libs:libsc2ui/src"
import "pear:host"
import "pear:text"

PEARLINE :: #load("pearline.lua", string)

@(private = "file")
PRIMITIVES := [?]host.Primitive {
    {"text", "save", text_save},
    {"find", "open", find_open},
}

@(private = "file")
HOOKS :: host.Hooks {
    folder = proc(host: ^host.Host) -> string { return os.dir(ui.path_string(&pome_from(host).shown.path)) },
    output = host.say,
    run_ended = proc(host: ^host.Host) {},
    texts = proc(host: ^host.Host) -> []^text.Text {
        found := make([]^text.Text, 1, context.temp_allocator)
        found[0] = &pome_from(host).shown
        return found
    },
    shown = proc(host: ^host.Host) -> int { return 1 },
    text_at = proc(host: ^host.Host, number: int) -> (^text.Text, bool) { return &pome_from(host).shown, number == 1 },
    edited_at = proc(host: ^host.Host, number: int) -> ([]text.Text, bool) {
        return ([^]text.Text)(&pome_from(host).shown)[:1], number == 1
    },
    question_up = proc(host: ^host.Host) -> bool { return false },
    bind_in_scope = proc(app: ^host.Host, bind: host.Bind) -> bool { return true },
}

lua_start :: proc(pome: ^Pome) {
    pome.name, pome.shipped, pome.hooks = "pome", PEARLINE, HOOKS
    host.lua_start(pome, proc(state: ^lua.State) { host.primitives_global(state, "pome", PRIMITIVES[:]) })
}

pome_from :: proc(host: ^host.Host) -> ^Pome {
    return container_of(host, Pome, "shared")
}

@(private = "file")
pome_of :: proc(state: ^lua.State) -> ^Pome {
    return pome_from(host.host_of(state))
}

// (text): writes its file.
@(private = "file")
text_save :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    text_argument(state, 1)
    said, saved := host.text_save(pome, &pome.shown)
    if !saved {
        return host.fail(state, said)
    }
    return host.give(state, said)
}

// (text): ctrl+f's popup over it.
@(private = "file")
find_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    text_argument(state, 1)
    if host.popup_up(pome) {
        return host.fail(state, "answer the popup first")
    }
    if problem, opened := host.find_open(pome, &pome.shown, 1, ui.fixed_string(&pome.find_query)); !opened {
        return host.fail(state, problem)
    }
    return 0
}

@(private = "file")
text_argument :: proc(state: ^lua.State, position: c.int) {
    if lua.L_checkinteger(state, position) != 1 {
        host.fail(state, "pome has one text, 1")
    }
}
