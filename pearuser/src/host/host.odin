// (hole pear-shared-out :tags (extract pome pearuser build) :sev polish) pome imports host, text, helix, grammar, unsaved and rust-util-deps from pearuser's folder; the shared editor core should live in libs/ so neither app reaches into the other.
// What pearuser and pome share: the Lua state lines run in and the status message. Each app
// embeds a Host, as it embeds ui.App.
package host

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import pearline "libs:libpearline/src"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"
import "../grammar"
import "../helix"
import "../text"

SHIPPED :: #load("pearline.lua", string)  // the ops both apps ship, before each app's own
SHIPPED_CHUNK :: "=pearline.lua"
REGISTRY :: "host"  // the registry's light userdata: the ^Host

Host :: struct {
    using app: ui.App,
    name:      string,  // the user's Lua is ~/.config/<name>/pearline.lua
    shipped:   string,  // the app's pearline.lua; lua_start puts the host's in front of it
    lua:       ^lua.State,  // where lines run
    message:   [MESSAGE_CAPACITY]u8,  // the bottom strip until the next key or click
    message_length: int,  // 0 for none
    waiting:   Slots(Waiting, JOBS_MAX),  // lines waiting on a run off the frame
    settings:  Settings,
    grammar_builds: Slots(grammar.Build, JOBS_MAX),
    hooks:     Hooks,
    workspace: ui.Path,  // the folder the app started in, unless changed since
    finder:    Maybe(Finder),  // fff's index, of the folder the last pick was from
    picker:    ^Picker,  // while a pick is asked
    scan_timer: ui.Timer,  // due when the picker searches a folder still scanned again; opened at the first pick
    find:      ^Find,  // while ctrl+f's popup is up
    grammars:  ^Grammars,  // while its popup is up
    index_asked: Maybe(Index_Question),
    save_asked:  ^text.Text,  // a save over its changed file, until answered
    reload_asked: Maybe(Reload_Question),  // until answered
    disk_checked: Disk_Checked,
    texts_opened: u64,  // the last text_open's id
    command_line: Field,  // the bottom strip, while typed in
    command_line_completion: Completion,
    programs:     Programs,
    command_line_history: [dynamic]string,  // the lines run, oldest first
    history_path: Maybe(ui.Path),  // none when there is no home for it, or its file could not be read
    language_servers: ^helix.Language_Servers,
    places_asked:     Maybe(Places_Asked),
    formatting_asked: Maybe(Formatting_Asked),
    edit_asked:       Maybe(Edit_Asked),
}

// What the app answers for its lines; each is set before lua_start.
Hooks :: struct {
    folder:    proc(host: ^Host) -> string,  // where runs start and relative paths are from; temp-allocated
    workspace: proc(host: ^Host) -> string,  // %w, the pickers' root; temp-allocated
    output:    proc(host: ^Host, line: ^lua.State, text: string),  // a line's last value, and its runs' stderr
    line_ended: proc(host: ^Host, line: ^lua.State),  // after it says its problem, if any
    run_ended: proc(host: ^Host),  // after each of the host's runs
    texts:     proc(host: ^Host) -> []^text.Text,  // every open one; temp-allocated
    shown:     proc(host: ^Host) -> int,  // the number Lua names what is shown by
    text_at:   proc(host: ^Host, number: int) -> (^text.Text, bool),  // the text Lua's number names
    edited_at: proc(host: ^Host, number: int) -> ([]text.Text, bool),  // that text, or what it edits as texts
    question_up: proc(host: ^Host) -> bool,  // one of the app's own popups
    bind_in_scope: proc(host: ^Host, bind: Bind) -> bool,  // whether its scope holds now
}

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

// Made once, at start: libpearline's ops table and shorthands, the app's primitives, its shipped
// Lua, then the user's file. Problems go to the status line.
lua_start :: proc(host: ^Host, app_primitives_open: proc(state: ^lua.State)) {
    state := lua.L_newstate()
    lua.L_openlibs(state)
    lua.pushlightuserdata(state, host)
    lua.setfield(state, lua.REGISTRYINDEX, REGISTRY)
    callbacks := pearline.Host{piece_run, words_expand, line_say, line_file_replace}
    pearline.open(state, &callbacks)
    primitives_open(state)
    app_primitives_open(state)
    host.shipped = strings.concatenate({SHIPPED, host.shipped})
    if !pearline.ship(state, strings.clone_to_cstring(host.shipped, context.temp_allocator), SHIPPED_CHUNK) {
        say(host, lua_string(state, -1))
        lua.pop(state, 1)
    }
    host.lua = state
    if told := user_lua_load(host); len(told) > 0 {
        say(host, strings.join(told, "; ", context.temp_allocator))
    }
}

// The host a Lua state runs for.
host_of :: proc(state: ^lua.State) -> ^Host {
    lua.getfield(state, lua.REGISTRYINDEX, REGISTRY)
    host := (^Host)(lua.touserdata(state, -1))
    lua.pop(state, 1)
    return host
}

MESSAGE_CAPACITY :: 512  // the strip is one row

// Puts message in the status line.
say :: proc(host: ^Host, message: string) {
    host.message_length = copy(host.message[:], message)
}

// Empty for none.
message_text :: proc(host: ^Host) -> string {
    return string(host.message[:host.message_length])
}

message_clear :: proc(host: ^Host) {
    host.message_length = 0
}

// The user's file over the shipped Lua, again; gives what libpearline tells the user.
// Temp-allocated.
user_lua_load :: proc(host: ^Host) -> []string {
    state := host.lua
    pearline.user_load(state, strings.clone_to_cstring(user_lua_path(host), context.temp_allocator))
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
user_lua_path :: proc(host: ^Host) -> string {
    return ui.path_expand(fmt.tprintf("~/.config/%s/pearline.lua", host.name))
}

// Writes the user's file from the overlay's text, loads it again and shows it as it is now. What
// to say, or the problem.
overlay_save :: proc(host: ^Host, overlay: ^text.Text) -> (said: string, ok: bool) {
    state := host.lua
    edited := text.contents(overlay)
    if !pearline.overlay_save(state, strings.clone_to_cstring(edited, context.temp_allocator)) {
        problem := fmt.tprintf("not saved: %s", lua_string(state, -1))
        lua.pop(state, 1)
        return problem, false
    }
    told := user_lua_load(host)
    overlay_show(host, overlay)
    lines := make([dynamic]string, context.temp_allocator)
    append(&lines, fmt.tprintf("saved %s", user_lua_path(host)))
    append(&lines, ..told)
    return strings.join(lines[:], "; ", context.temp_allocator), true
}

// The function at the caret goes between the user's and the shipped one.
overlay_toggle :: proc(host: ^Host, overlay: ^text.Text) -> (problem: string, ok: bool) {
    state := host.lua
    shown := text.contents(overlay)
    if !pearline.overlay_toggle(state, strings.clone_to_cstring(shown, context.temp_allocator), i32(text.caret_line(overlay) + 1)) {
        problem = lua_string(state, -1)
        lua.pop(state, 1)
        return problem, false
    }
    told := user_lua_load(host)
    overlay_show(host, overlay)
    if len(told) > 0 {
        say(host, strings.join(told, "; ", context.temp_allocator))
    }
    return "", true
}

@(private = "file")
overlay_show :: proc(host: ^Host, overlay: ^text.Text) {
    if contents, problem, ok := overlay_read(host); ok {
        text.contents_replace(overlay, contents)
    } else {
        say(host, problem)
    }
}

// The shipped Lua with the user's functions in place. Temp-allocated.
overlay_read :: proc(host: ^Host) -> (contents, problem: string, ok: bool) {
    state := host.lua
    read := pearline.overlay_push(state)
    defer lua.pop(state, 1)
    if !read {
        return "", fmt.tprintf("cannot show your Lua: %s", lua_string(state, -1)), false
    }
    return lua_string(state, -1), "", true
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
lua_ops :: proc(host: ^Host) -> []Described {
    lua.getglobal(host.lua, "pearline")
    return described_take(host.lua)
}

// The shorthands, by name, % left off.
lua_shorthands :: proc(host: ^Host) -> []Described {
    pearline.shorthands_push(host.lua)
    return described_take(host.lua)
}

// The functions in the table on top of the stack, which is popped. Temp-allocated.
described_take :: proc(state: ^lua.State) -> []Described {
    found := make([dynamic]Described, context.temp_allocator)
    sources := make(map[string][]string, context.temp_allocator)
    lua.pushnil(state)
    for lua.next(state, -2) != 0 {
        if lua.type(state, -2) == .STRING && lua.type(state, -1) == .FUNCTION {
            append(&found, Described{lua_string(state, -2), description_take(state, &sources)})
        } else {
            lua.pop(state, 1)
        }
    }
    lua.pop(state, 1)
    slice.sort_by(found[:], proc(first, second: Described) -> bool { return first.name < second.name })
    return found[:]
}

// The -- lines right above the function on top of the stack, which is popped, joined by spaces.
// sources holds each source's lines, read once. Temp-allocated.
@(private = "file")
description_take :: proc(state: ^lua.State, sources: ^map[string][]string) -> string {
    debug: lua.Debug
    lua.getinfo(state, ">S", &debug)
    source := string(debug.source)
    if source not_in sources {
        sources[strings.clone(source, context.temp_allocator)] = source_lines(host_of(state), source)
    }
    lines, defined := sources[source], int(debug.linedefined)
    if defined < 1 || defined > len(lines) {
        return ""
    }
    first := defined - 1
    for first > 0 && strings.has_prefix(strings.trim_left_space(lines[first - 1]), "--") {
        first -= 1
    }
    comments := make([dynamic]string, context.temp_allocator)
    for line in lines[first:defined - 1] {
        append(&comments, strings.trim_space(strings.trim_left(strings.trim_left_space(line), "-")))
    }
    return strings.join(comments[:], " ", context.temp_allocator)
}

// None for a source that is neither the shipped Lua nor a file that can be read. Temp-allocated.
@(private = "file")
source_lines :: proc(host: ^Host, source: string) -> []string {
    if source == SHIPPED_CHUNK {
        return strings.split_lines(host.shipped, context.temp_allocator)
    }
    if !strings.has_prefix(source, "@") {
        return nil
    }
    text, _ := os.read_entire_file(source[1:], context.temp_allocator)
    return strings.split_lines(string(text), context.temp_allocator)
}

// libpearline's say(text), and the primitive say(text).
line_say :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    say(host_of(state), lua_string(state, 1))
    return 0
}

@(private = "file")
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

// A context for Odin code that Lua calls.
lua_context :: proc "contextless" () -> runtime.Context {
    return runtime.default_context()
}
