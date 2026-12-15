// Lines are libpearline's (../../libs/libpearline/README.md): each runs as a Lua coroutine on
// the frame. A primitive that waits yields it; whatever holds the line then resumes it once the
// wait ends: a run off the frame, the picker, a password popup.
package pearuser

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import pearline "libs:libpearline/src"
import ui "libs:libsc2ui/src"
import "terminal"
import lua "vendor:lua/5.4"
import "host"

LINES :: "pearuser.lines"  // the registry's table of running lines, which keeps them from the collector

// A line waiting on a run off the frame, and how the run's end is given back.
Waiting :: struct {
    line:   ^lua.State,
    run:    Step_Run,
    giving: Giving,
    asking: bool,  // a password question holds it until the run starts again
}

Giving :: enum {
    Piece,  // the output and the exit status
    Words,  // the words bash printed, one per \0
    Output,  // the output; a nonzero exit is an error with its stderr
    Test,  // true on exit 0
    Paths,  // the output's lines; a failure is an error
}

// Runs it until it ends or waits.
// (hole host-lines :tags (extract pearuser pome) :sev gap) lines, Waiting, the watchdog and Slots take ^Pearuser; they go to the host as line_start(^Host, text), shell and program runs with them, file operations staying pearuser's.
line_start :: proc(pearuser: ^Pearuser, text: string) {
    state := pearuser.lua
    line := pearline.start(state, strings.clone_to_cstring(text, context.temp_allocator))
    lua.L_getsubtable(state, lua.REGISTRYINDEX, LINES)
    lua.pushvalue(state, -2)
    lua.pushboolean(state, true)
    lua.rawset(state, -3)
    lua.pop(state, 2)
    lua.sethook(line, watchdog, lua.MASKCOUNT, 10000)
    line_resume(pearuser, line, 0)
}

// The wait ended: values go back as what the primitive that waited gives.
line_give :: proc(pearuser: ^Pearuser, line: ^lua.State, values: ..host.Lua_Value) {
    lua.pushboolean(line, true)
    for value in values {
        host.lua_value_push(line, value)
    }
    line_resume(pearuser, line, i32(len(values)) + 1)
}

// The wait failed: the primitive that waited raises problem.
line_fail :: proc(pearuser: ^Pearuser, line: ^lua.State, problem: string) {
    lua.pushboolean(line, false)
    host.lua_value_push(line, problem)
    line_resume(pearuser, line, 2)
}

// The line ends where it waits; nothing after runs, || included.
line_drop :: proc(pearuser: ^Pearuser, line: ^lua.State) {
    state := pearuser.lua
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

// After the wait: true and the values, or false and the problem, raised here.
@(private = "file")
wait_resumed :: proc "c" (state: ^lua.State, status: c.int, ctx: lua.KContext) -> c.int {
    if !lua.toboolean(state, 1) {
        return c.int(lua.error(state))
    }
    lua.remove(state, 1)
    return lua.gettop(state)
}

// The line's last output goes to the workspace terminal; a problem goes to the status line.
// (hole host-lines) a line's last output goes to pearuser's workspace terminal; a host hook takes it, pome's pane showing the run.
@(private = "file")
line_resume :: proc(pearuser: ^Pearuser, line: ^lua.State, arguments: i32) {
    deadline = time.tick_add(time.tick_now(), LUA_TIME_LIMIT)
    results: c.int
    switch lua.resume(line, nil, arguments, &results) {
    case .YIELD:
        lua.pop(line, results)
        return
    case .OK:
        if results > 0 && lua.type(line, -1) == .STRING {
            strings.write_string(&pearuser.workspace_terminal_output, strings.trim_right_space(host.lua_string(line, -1)))
            strings.write_byte(&pearuser.workspace_terminal_output, '\n')
        }
    case .ERRRUN, .ERRSYNTAX, .ERRMEM, .ERRERR, .ERRFILE:
        host.say(pearuser, host.lua_string(line, -1))
    }
    line_drop(pearuser, line)
}

// Once the workspace terminal has started and is at its prompt, lines' output shows there.
workspace_terminal_output_take :: proc(pearuser: ^Pearuser) {
    if strings.builder_len(pearuser.workspace_terminal_output) > 0 && terminal.print(&pearuser.workspace_terminal, strings.to_string(pearuser.workspace_terminal_output)) == nil {
        strings.builder_reset(&pearuser.workspace_terminal_output)
    }
}

// Starts work; the line waits until it ends.
waiting_start :: proc(pearuser: ^Pearuser, line: ^lua.State, giving: Giving, text, input: string, work: Work) -> c.int {
    waiting, taken := slot_take(&pearuser.waiting)
    if !taken {
        work := work
        work_free(&work)
        return fail(line, fmt.tprintf("%d runs are waiting already", JOBS_MAX))
    }
    waiting.line, waiting.giving = line, giving
    step_run_start(&waiting.run, work, text, input, line_folder(pearuser))
    return line_wait(line)
}

// Lines whose run has ended go on.
waiting_take :: proc(pearuser: ^Pearuser) {
    for waiting in slots_used(&pearuser.waiting) {
        if !waiting.asking && step_run_done(&waiting.run) {
            waiting_finish(pearuser, waiting)
        }
    }
}

// A file operation that needs an archive's password asks for it, then runs again.
// (hole host-lines) listings_refresh and the archive password retry are pearuser's; an app hook after each run.
@(private = "file")
waiting_finish :: proc(pearuser: ^Pearuser, waiting: ^Waiting) {
    run := &waiting.run
    listings_refresh(pearuser)
    if lock, locked := run.archive_locked.?; locked && !popup_up(pearuser) {
        waiting.asking = true
        password_ask(pearuser, lock.archive, lock.problem, Step_Retry{waiting})
        return
    }
    line := waiting.line
    defer waiting_free(pearuser, waiting)
    if run.problem != nil {
        line_fail(pearuser, line, fmt.tprintf("%s does not start: %s", step_run_text(run), os.error_string(run.problem)))
        return
    }
    output := strings.clone(string(run.output), context.temp_allocator)
    errors := strings.trim_space(string(run.errors))
    failure := errors != "" ? strings.clone(errors, context.temp_allocator) : fmt.tprintf("%s exited %d", step_run_text(run), run.exit_code)
    switch waiting.giving {
    case .Piece:
        if run.exit_code != 0 && errors != "" {
            host.say(pearuser, failure)
        }
        line_give(pearuser, line, output, run.exit_code)
    case .Test:
        line_give(pearuser, line, run.exit_code == 0)
    case .Words, .Output, .Paths:
        if run.exit_code != 0 {
            line_fail(pearuser, line, failure)
            return
        }
        #partial switch waiting.giving {
        case .Words:
            words := strings.split(output, "\x00", context.temp_allocator)
            line_give(pearuser, line, words[:len(words) - 1])  // the last is after the last \0
        case .Output:
            line_give(pearuser, line, output)
        case .Paths:
            line_give(pearuser, line, lines_of(strings.trim_space(output)))
        }
    }
}

// Its lines; none from empty text. Temp-allocated.
@(private = "file")
lines_of :: proc(text: string) -> []string {
    if text == "" {
        return {}
    }
    return strings.split_lines(text, context.temp_allocator)
}

// Runs its work again, the passwords held now in it.
waiting_restart :: proc(pearuser: ^Pearuser, waiting: ^Waiting) {
    old := waiting.run
    work := old.work
    #partial switch &each in work {
    case Copy_Work:
        each = copy_work_make(pearuser, ui.path_string(&each.folder))
    case Extract_Work:
        each = {each.folder, passwords_clone(pearuser)}
    }
    waiting.run = {}
    step_run_start(&waiting.run, work, step_run_text(&old), old.input, ui.path_string(&old.folder))
    step_run_free(&old)
    waiting.asking = false
}

waiting_free :: proc(pearuser: ^Pearuser, waiting: ^Waiting) {
    step_run_free(&waiting.run)
    slot_give(&pearuser.waiting, waiting)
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
