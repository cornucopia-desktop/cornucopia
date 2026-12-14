// The Lua state lines run in: libpearline's ops table and shorthands, the pearuser table of
// primitives, the shipped pearline.lua, then the user's one file, <config>/pearuser/pearline.lua,
// loaded by libpearline.
package pearuser

import "core:c"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import pearline "libs:libpearline/src"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"
import "text"

PEARLINE :: #load("pearline.lua", string)
PEARLINE_CHUNK :: "=pearline.lua"

// (hole pearline-host :tags (pearuser pome) :sev gap) the Lua state, lines, binds, the command line and the popups all take ^Pearuser; pome needs them as a Host both apps embed.
HOST :: "pearuser.host"  // the registry's light userdata: the ^Pearuser

// What Odin gives to Lua.
Lua_Value :: union #no_nil {
    string,
    int,
    bool,
    []string,
}

// An op's or a shorthand's name, and the -- lines above its function.
Described :: struct {
    name, description: string,
}

// Made once, at start, as pearuser.lua. Problems go to the status line.
lua_start :: proc(pearuser: ^Pearuser) {
    state := lua.L_newstate()
    lua.L_openlibs(state)
    lua.pushlightuserdata(state, pearuser)
    lua.setfield(state, lua.REGISTRYINDEX, HOST)
    host := pearline.Host{piece_run, words_expand, line_say, line_file_replace}
    pearline.open(state, &host)
    primitives_open(state)
    if !pearline.ship(state, strings.clone_to_cstring(PEARLINE, context.temp_allocator), PEARLINE_CHUNK) {
        say(pearuser, lua_string(state, -1))
        lua.pop(state, 1)
    }
    pearuser.lua = state
    if told := user_lua_load(pearuser); len(told) > 0 {
        say(pearuser, strings.join(told, "; ", context.temp_allocator))
    }
}

// The user's file over the shipped Lua, again; gives what libpearline tells the user.
// Temp-allocated.
user_lua_load :: proc(pearuser: ^Pearuser) -> []string {
    state := pearuser.lua
    pearline.user_load(state, strings.clone_to_cstring(user_lua_path(), context.temp_allocator))
    told := make([dynamic]string, context.temp_allocator)
    for index in 1 ..= lua.rawlen(state, -1) {
        lua.rawgeti(state, -1, lua.Integer(index))
        append(&told, lua_string(state, -1))
        lua.pop(state, 1)
    }
    lua.pop(state, 1)
    return told[:]
}

// Temp-allocated.
user_lua_path :: proc() -> string {
    return ui.path_expand("~/.config/pearuser/pearline.lua")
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
        broken := lua_string(pearuser.lua, -1)
        lua.pop(pearuser.lua, 1)
        text_tab_open(pearuser, user_lua_path())  // its save loads it again
        say(pearuser, broken)
        return "", true
    }
    contents, read_problem, read := overlay_read(pearuser)
    if !read {
        return read_problem, false
    }
    shown: Lua_Overlay
    text.open_contents(&shown.text, user_lua_path(), contents)
    highlight_start(pearuser, &shown.text)
    tab_add(pearuser, shown)
    return "", true
}

// Writes the user's file, loads it again and shows the overlay as it is now. What to say, or the
// problem.
lua_overlay_save :: proc(pearuser: ^Pearuser, overlay: ^Lua_Overlay) -> (said: string, ok: bool) {
    state := pearuser.lua
    edited := text.contents(&overlay.text, context.temp_allocator)
    if !pearline.overlay_save(state, strings.clone_to_cstring(edited, context.temp_allocator)) {
        problem := fmt.tprintf("not saved: %s", lua_string(state, -1))
        lua.pop(state, 1)
        return problem, false
    }
    told := user_lua_load(pearuser)
    overlay_show(pearuser, overlay)
    lines := make([dynamic]string, context.temp_allocator)
    append(&lines, fmt.tprintf("saved %s", user_lua_path()))
    append(&lines, ..told)
    return strings.join(lines[:], "; ", context.temp_allocator), true
}

// The function at the caret goes between the user's and the shipped one.
lua_overlay_toggle :: proc(pearuser: ^Pearuser, overlay: ^Lua_Overlay) -> (problem: string, ok: bool) {
    state := pearuser.lua
    shown := text.contents(&overlay.text, context.temp_allocator)
    if !pearline.overlay_toggle(state, strings.clone_to_cstring(shown, context.temp_allocator), i32(text.caret_line(&overlay.text) + 1)) {
        problem = lua_string(state, -1)
        lua.pop(state, 1)
        return problem, false
    }
    told := user_lua_load(pearuser)
    overlay_show(pearuser, overlay)
    if len(told) > 0 {
        say(pearuser, strings.join(told, "; ", context.temp_allocator))
    }
    return "", true
}

@(private = "file")
overlay_show :: proc(pearuser: ^Pearuser, overlay: ^Lua_Overlay) {
    if contents, problem, ok := overlay_read(pearuser); ok {
        text.contents_replace(&overlay.text, contents)
    } else {
        say(pearuser, problem)
    }
}

// Temp-allocated.
@(private = "file")
overlay_read :: proc(pearuser: ^Pearuser) -> (contents, problem: string, ok: bool) {
    state := pearuser.lua
    read := pearline.overlay_push(state)
    defer lua.pop(state, 1)
    if !read {
        return "", fmt.tprintf("cannot show your Lua: %s", lua_string(state, -1)), false
    }
    return lua_string(state, -1), "", true
}

// The pearuser a Lua state runs for.
pearuser_of :: proc(state: ^lua.State) -> ^Pearuser {
    lua.getfield(state, lua.REGISTRYINDEX, HOST)
    pearuser := (^Pearuser)(lua.touserdata(state, -1))
    lua.pop(state, 1)
    return pearuser
}

lua_value_push :: proc(state: ^lua.State, value: Lua_Value) {
    switch value in value {
    case string:
        lua.pushlstring(state, cstring(raw_data(value)), len(value))
    case int:
        lua.pushinteger(state, lua.Integer(value))
    case bool:
        lua.pushboolean(state, b32(value))
    case []string:
        lua.createtable(state, c.int(len(value)), 0)
        for each, index in value {
            lua_value_push(state, each)
            lua.rawseti(state, -2, lua.Integer(index + 1))
        }
    }
}

// The ops, by name.
lua_ops :: proc(pearuser: ^Pearuser) -> []Described {
    lua.getglobal(pearuser.lua, "pearline")
    return described_take(pearuser.lua)
}

// The shorthands, by name, % left off.
lua_shorthands :: proc(pearuser: ^Pearuser) -> []Described {
    pearline.shorthands_push(pearuser.lua)
    return described_take(pearuser.lua)
}

// The functions in the table on top of the stack, which is popped. Temp-allocated.
described_take :: proc(state: ^lua.State) -> []Described {
    found := make([dynamic]Described, context.temp_allocator)
    lua.pushnil(state)
    for lua.next(state, -2) != 0 {
        if lua.type(state, -2) == .STRING && lua.type(state, -1) == .FUNCTION {
            append(&found, Described{lua_string(state, -2), description_take(state)})
        } else {
            lua.pop(state, 1)
        }
    }
    lua.pop(state, 1)
    slice.sort_by(found[:], proc(first, second: Described) -> bool { return first.name < second.name })
    return found[:]
}

// The -- lines right above the function on top of the stack, which is popped, joined by spaces.
// Temp-allocated.
@(private = "file")
description_take :: proc(state: ^lua.State) -> string {
    debug: lua.Debug
    lua.getinfo(state, ">S", &debug)
    source := string(debug.source)
    text := ""
    switch {
    case source == PEARLINE_CHUNK:
        text = PEARLINE
    case strings.has_prefix(source, "@"):
        read, problem := os.read_entire_file(source[1:], context.temp_allocator)
        if problem != nil {
            return ""
        }
        text = string(read)
    case:
        return ""
    }
    lines := strings.split_lines(text, context.temp_allocator)
    first := int(debug.linedefined) - 1
    for first > 0 && strings.has_prefix(strings.trim_left_space(lines[first - 1]), "--") {
        first -= 1
    }
    comments := make([dynamic]string, context.temp_allocator)
    for line in lines[first:max(first, int(debug.linedefined) - 1)] {
        append(&comments, strings.trim_space(strings.trim_left(strings.trim_left_space(line), "-")))
    }
    return strings.join(comments[:], " ", context.temp_allocator)
}

// libpearline's piece_run(text, input): bash -c text in line_folder; gives the output and
// the exit status.
@(private = "file")
piece_run :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    pearuser := pearuser_of(state)
    text := lua_string(state, 1)
    return waiting_start(pearuser, state, .Piece, text, lua_string(state, 2), Shell_Work(strings.clone(text)))
}

// libpearline's words_expand(text): the words bash makes of text.
@(private = "file")
words_expand :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    pearuser := pearuser_of(state)
    text := lua_string(state, 1)
    script := fmt.tprintf("set -- %s && for word do printf '%%s\\0' \"$word\"; done", text)
    return waiting_start(pearuser, state, .Words, text, "", Shell_Work(strings.clone(script)))
}

// libpearline's say(text), and the primitive say(text).
line_say :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    say(pearuser_of(state), lua_string(state, 1))
    return 0
}

line_file_replace :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    path, text := lua_string(state, 1), lua_string(state, 2)
    if problem := ui.file_replace_with_string(path, text); problem != nil {
        lua.pushnil(state)
        lua.pushstring(state, fmt.ctprintf("cannot write %s: %s", path, os.error_string(problem)))
        return 2
    }
    lua.pushboolean(state, true)
    return 1
}

// Temp-allocated.
lua_string :: proc(state: ^lua.State, index: i32) -> string {
    length: uint
    text := lua.L_tostring(state, index, &length)
    defer lua.pop(state, 1)
    return strings.clone(string((cast([^]u8)text)[:length]), context.temp_allocator)
}
