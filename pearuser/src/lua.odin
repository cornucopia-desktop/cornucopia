// pearline's Lua functions: blocks and gates. pearline.lua's first, then the user's files from
// <config>/pearuser/lua/, each function kept in the table pearline under its name. A user's
// replaces a shipped one of the same name, and the status says so.
package pearuser

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import ui "figlibs:libsc2ui/src"
import lua "vendor:lua/5.4"

PEARLINE :: #load("pearline.lua", string)

// (hole lua-overlay-view :tags lines :needs shipped-ops :sev gap) no tab shows the shipped ops with the user's in their place, and there is no edit_op; replaced names go to the status line only.
// Names pearline.lua had whose function the user's files replaced, space-separated.
REPLACED_FIND :: `
local replaced = {}
for name, function_shipped in pairs(pearline_shipped) do
    if pearline[name] ~= function_shipped then replaced[#replaced + 1] = name end
end
table.sort(replaced)
return table.concat(replaced, " ")`

// Made once, at start. Problems go to the status line.
lua_start :: proc(pearuser: ^Pearuser) -> ^lua.State {
    state := lua.L_newstate()
    lua.L_openlibs(state)
    // (hole lua-api :tags lines :sev gap) Lua gets no pearuser table: ops cannot read or change tabs, listings, the workspace, drives or bookmarks.
    lua.newtable(state)
    lua.setglobal(state, "pearline")
    if problem, ok := chunk_run(state, PEARLINE, "pearline.lua", 0); !ok {
        say(pearuser, problem)
    }
    chunk_run(state, "pearline_shipped = {} for name, shipped in pairs(pearline) do pearline_shipped[name] = shipped end", "pearuser", 0)
    folder := fmt.tprintf("%s/pearuser/lua", ui.config_home())
    infos, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
    slice.sort_by(infos, proc(first, second: os.File_Info) -> bool { return first.name < second.name })
    for info in infos {
        if !strings.has_suffix(info.name, ".lua") {
            continue
        }
        text, read_problem := os.read_entire_file(info.fullpath, context.temp_allocator)
        if read_problem != nil {
            say(pearuser, fmt.tprintf("cannot read %s: %s", info.fullpath, os.error_string(read_problem)))
            continue
        }
        if problem, ok := chunk_run(state, string(text), info.name, 0); !ok {
            say(pearuser, problem)
        }
    }
    if _, ok := chunk_run(state, REPLACED_FIND, "pearuser", 1); ok {
        if replaced := string(lua.tostring(state, -1)); replaced != "" {
            say(pearuser, fmt.tprintf("your Lua replaces pearline's %s", replaced))
        }
        lua.pop(state, 1)
    }
    return state
}

lua_function_find :: proc(state: ^lua.State, name: string) -> bool {
    lua.getglobal(state, "pearline")
    lua.getfield(state, -1, strings.clone_to_cstring(name, context.temp_allocator))
    found := lua.isfunction(state, -1)
    lua.pop(state, 2)
    return found
}

// A block must give back a string. Temp-allocated.
lua_call_block :: proc(state: ^lua.State, words: []string, value: string) -> (output, problem: string, ok: bool) {
    if call_problem, called := lua_call(state, words, value); !called {
        return "", call_problem, false
    }
    defer lua.pop(state, 1)
    if lua.type(state, -1) != .STRING {
        return "", fmt.tprintf("%s gave a %s; a block gives a string", words[0], lua.typename(state, lua.type(state, -1))), false
    }
    return lua_string(state, -1), "", true
}

// A gate must give back a boolean.
lua_call_gate :: proc(state: ^lua.State, words: []string, value: string) -> (passed: bool, problem: string, ok: bool) {
    if call_problem, called := lua_call(state, words, value); !called {
        return false, call_problem, false
    }
    defer lua.pop(state, 1)
    if lua.type(state, -1) != .BOOLEAN {
        return false, fmt.tprintf("%s gave a %s; a gate gives a boolean", words[0], lua.typename(state, lua.type(state, -1))), false
    }
    return bool(lua.toboolean(state, -1)), "", true
}

// The function called with the value and the step's other words; its one result left on the
// stack.
@(private = "file")
lua_call :: proc(state: ^lua.State, words: []string, value: string) -> (problem: string, ok: bool) {
    lua.getglobal(state, "pearline")
    lua.getfield(state, -1, strings.clone_to_cstring(words[0], context.temp_allocator))
    lua.L_checkstack(state, i32(len(words)), "pearline: too many words")
    lua.pushlstring(state, cstring(raw_data(value)), len(value))
    for word in words[1:] {
        lua.pushlstring(state, cstring(raw_data(word)), len(word))
    }
    deadline = time.tick_add(time.tick_now(), LUA_TIME_LIMIT)
    lua.sethook(state, watchdog, lua.MASKCOUNT, 10000)
    called := lua.pcall(state, i32(len(words)), 1, 0)
    lua.sethook(state, nil, {}, 0)
    lua.remove(state, -2)  // pearline
    if lua.Status(called) != .OK {
        problem = lua_string(state, -1)
        lua.pop(state, 1)
        return problem, false
    }
    return "", true
}

// Runs text, leaving results on the stack.
@(private = "file")
chunk_run :: proc(state: ^lua.State, text, name: string, results: i32) -> (problem: string, ok: bool) {
    loaded := lua.L_loadbuffer(state, raw_data(text), len(text), strings.clone_to_cstring(name, context.temp_allocator))
    if loaded == .OK && lua.Status(lua.pcall(state, 0, results, 0)) == .OK {
        return "", true
    }
    problem = lua_string(state, -1)
    lua.pop(state, 1)
    return problem, false
}

// Temp-allocated.
@(private = "file")
lua_string :: proc(state: ^lua.State, index: i32) -> string {
    length: uint
    text := lua.tolstring(state, index, &length)
    return strings.clone(string((cast([^]u8)text)[:length]), context.temp_allocator)
}

LUA_TIME_LIMIT :: time.Second

// When the running function is stopped. One Lua state, run on the frame, so one deadline.
@(private = "file")
deadline: time.Tick

// Every 10000 instructions, a function past its time is stopped with an error.
@(private = "file")
watchdog :: proc "c" (state: ^lua.State, debug: ^lua.Debug) {
    if time.tick_diff(deadline, time.tick_now()) > 0 {
        lua.L_error(state, "a pearline function ran past its 1 second limit")
    }
}
