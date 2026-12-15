// Lines are libpearline's (../../../libs/libpearline/README.md): each runs as a Lua coroutine on
// the frame. A primitive that waits yields it; whatever holds the line then resumes it once the
// wait ends: a run off the frame, the picker, a password popup.
package host

import "core:c"
import "core:strings"
import "core:time"
import pearline "libs:libpearline/src"
import lua "vendor:lua/5.4"

LINES :: "host.lines"  // the registry's table of running lines, which keeps them from the collector

// Runs it until it ends or waits; the line it runs as, which the hooks are given.
line_start :: proc(host: ^Host, text: string) -> ^lua.State {
    state := host.lua
    line := pearline.start(state, strings.clone_to_cstring(text, context.temp_allocator))
    lua.L_getsubtable(state, lua.REGISTRYINDEX, LINES)
    lua.pushvalue(state, -2)
    lua.pushboolean(state, true)
    lua.rawset(state, -3)
    lua.pop(state, 2)
    lua.sethook(line, watchdog, lua.MASKCOUNT, 10000)
    line_resume(host, line, 0)
    return line
}

// The wait ended: values go back as what the primitive that waited gives.
line_give :: proc(host: ^Host, line: ^lua.State, values: ..Lua_Value) {
    lua.pushboolean(line, true)
    for value in values {
        lua_value_push(line, value)
    }
    line_resume(host, line, i32(len(values)) + 1)
}

// The wait failed: the primitive that waited raises problem.
line_fail :: proc(host: ^Host, line: ^lua.State, problem: string) {
    lua.pushboolean(line, false)
    lua_value_push(line, problem)
    line_resume(host, line, 2)
}

// The line ends where it waits; nothing after runs, || included.
line_drop :: proc(host: ^Host, line: ^lua.State) {
    state := host.lua
    lua.L_getsubtable(state, lua.REGISTRYINDEX, LINES)
    lua.pushthread(line)
    lua.xmove(line, state, 1)
    lua.pushnil(state)
    lua.rawset(state, -3)
    lua.pop(state, 1)
}

// Whether state is a running line's, which a primitive may wait in.
line_known :: proc(state: ^lua.State) -> bool {
    lua.L_getsubtable(state, lua.REGISTRYINDEX, LINES)
    lua.pushthread(state)
    known := lua.Type(lua.rawget(state, -2)) == .BOOLEAN
    lua.pop(state, 2)
    return known
}

// Yields the line it is called in; one of line_give, line_fail or line_drop ends the wait. For a
// primitive's last statement: return line_wait(state).
line_wait :: proc "c" (state: ^lua.State) -> c.int {
    lua.settop(state, 0)
    return c.int(lua.yield(state, 0, 0, wait_resumed))
}

// Raises problem; it never returns.
fail :: proc(state: ^lua.State, problem: string) -> c.int {
    lua_value_push(state, problem)
    return c.int(lua.error(state))
}

// After the wait: true and the values, or false and the problem, raised here.
@(private = "file")
wait_resumed :: proc "c" (state: ^lua.State, status: c.int, ctx: lua.KContext) -> c.int {
    if !lua.toboolean(state, 1) {
        return c.int(lua.error(state))
    }
    lua.remove(state, 1)
    return lua.gettop(state)
}

// The line's last output goes to the app; a problem goes to the status line.
@(private = "file")
line_resume :: proc(host: ^Host, line: ^lua.State, arguments: i32) {
    deadline = time.tick_add(time.tick_now(), LUA_TIME_LIMIT)
    results: c.int
    switch lua.resume(line, nil, arguments, &results) {
    case .YIELD:
        lua.pop(line, results)
        return
    case .OK:
        if results > 0 && lua.type(line, -1) == .STRING {
            host.hooks.output(host, line, strings.trim_right_space(lua_string(line, -1)))
        }
    case .ERRRUN, .ERRSYNTAX, .ERRMEM, .ERRERR, .ERRFILE:
        say(host, lua_string(line, -1))
    }
    line_drop(host, line)
    host.hooks.line_ended(host, line)
}

LUA_TIME_LIMIT :: time.Second

// When the running line is stopped. Lines run one at a time on the frame, so one deadline.
@(private = "file")
deadline: time.Tick

// Every 10000 instructions, a line past its time for this resume is stopped with an error.
@(private = "file")
watchdog :: proc "c" (state: ^lua.State, debug: ^lua.Debug) {
    if time.tick_diff(deadline, time.tick_now()) > 0 {
        lua.pushstring(state, "a line ran past its 1 second limit")
        lua.error(state)
    }
}
