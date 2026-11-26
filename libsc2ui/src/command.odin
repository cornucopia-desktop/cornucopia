package ui

import "core:fmt"
import "core:strings"
import cl "../../vendor/cl"
import mu "../../vendor/microui"
import fields "../../libsc2fields/src"

// One of the app's `:` commands. feed is what the line or a `|` handed it; output is what it
// hands on to the step after a `|`.
Command :: struct {
    name: string,
    run:  proc(app: ^App, arguments, feed: string) -> (output: string, ok: bool),
}

// Runs a line the way plumer does: `:` steps joined by `&&`, `||` and `|`. The feed goes to the
// first step. Shell steps are plumer's to run, so an app refuses them. Problems go to stderr,
// which is the session log.
line_run :: proc(app: ^App, line, feed: string) {
    chain: cl.Chain
    defer cl.reset(&chain)
    cl.parse(&chain, line, app, proc(app: ^App, name: string) -> string { return "" })
    first := true
    for step in cl.next(&chain) {
        input := feed if first else cl.piped(&chain, step) or_else ""
        first = false
        if step.shell {
            fmt.eprintfln("%s: shell steps run in plumer, not here: %s", app.app_id, step.text)
            cl.done(&chain, false)
            continue
        }
        name := cl.first_field(step.text)
        command, found := command_find(app, name)
        if !found {
            fmt.eprintfln("%s: no command :%s", app.app_id, name)
            cl.done(&chain, false)
            continue
        }
        output, ok := command.run(app, strings.trim_space(step.text[len(name):]), input)
        if step.feeds {
            cl.feed_set(&chain, output)
        }
        cl.done(&chain, ok)
    }
}

command_find :: proc(app: ^App, name: string) -> (Command, bool) {
    for command in app.commands {
        if command.name == name {
            return command, true
        }
    }
    return {}, false
}

// A line plumer sent, as line\0feed.
inbox_take :: proc(app: ^App) {
    if app.fields == nil {
        return
    }
    length: u32
    taken := fields.inbox_take(app.fields, &length)
    if taken == nil {
        return
    }
    line, _, feed := strings.partition(string(taken[:length]), "\x00")
    line_run(app, line, feed)
}

// The app's own `:` line: what is typed runs on return, the same way plumer's lines do.
Command_Line :: struct {
    text:   [512]u8,
    length: int,
}

command_line :: proc(app: ^App, line: ^Command_Line) -> (result: mu.Result_Set) {
    result = mu.textbox(app.ctx, line.text[:], &line.length)
    if .SUBMIT in result {
        typed := strings.trim_space(string(line.text[:line.length]))
        if typed != "" {
            line_run(app, typed if strings.has_prefix(typed, ":") else strings.concatenate({":", typed}, context.temp_allocator), "")
        }
        line.length = 0
    }
    return
}
