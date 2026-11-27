package pearuser

import "core:fmt"
import "core:strings"
import "core:thread"
import "core:time"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import "terminal"

// A one-line textbox in place of a bar, typed in until enter, escape or a click away.
Field :: struct {
    typing: bool,
    text:   [1024]u8,
    length: int,
}

// Takes the keys, text already in it.
field_open :: proc(pearuser: ^Pearuser, field: ^Field, text: string) {
    field.length = copy(field.text[:], text)
    field.typing = true
    mu.set_focus(pearuser.ctx, mu.get_id(pearuser.ctx, uintptr(&field.text)))
}

// The text, trimmed, once enter is pressed.
field_draw :: proc(pearuser: ^Pearuser, field: ^Field, rect: mu.Rect) -> (typed: string, entered: bool) {
    ctx := pearuser.ctx
    id := mu.get_id(ctx, uintptr(&field.text))
    result := mu.textbox_raw(ctx, field.text[:], &field.length, id, rect)
    if .SUBMIT in result {
        field.typing = false
        return strings.trim_space(string(field.text[:field.length])), true
    }
    if ui.navigation_presses(pearuser)[.ESCAPE] > 0 || ctx.focus_id != id {
        field.typing = false
    }
    return
}

// The bottom strip while it is typed in; enter runs it.
// (hole command-line-completion :tags pearuser :sev gap :needs (picker)) a path being typed is not completed.
command_line_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    if typed, entered := field_draw(pearuser, &pearuser.command_line, rect); entered {
        command_line_run(pearuser, typed)
    }
}

BASH_SHOW_AFTER :: 500 * time.Millisecond

// A pearuser line or bash, as config says. Bash runs in t0; if t0 is still busy after
// BASH_SHOW_AFTER, t0 is shown.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
    switch pearuser.configuration.language {
    case .Pearline:
        line_parse_run(pearuser, line)
    case .Bash:
        if refusal, refused := terminal.run(&pearuser.t0, line).?; refused {
            say(pearuser, fmt.tprintf("t0 cannot run it: %s", terminal.REFUSAL_TEXTS[refusal]))
            return
        }
        pearuser.bash_check = time.tick_add(time.tick_now(), BASH_SHOW_AFTER)
        thread.run(proc() {
            time.sleep(BASH_SHOW_AFTER)
            ui.wake()
        })
    }
}

// Once the bash run has had its time, t0 is shown if it is still busy.
bash_check_take :: proc(pearuser: ^Pearuser) {
    due, pending := pearuser.bash_check.?
    if !pending || time.tick_diff(due, time.tick_now()) < 0 {
        return
    }
    pearuser.bash_check = nil
    if terminal.busy(&pearuser.t0) {
        pearuser.shown = T0{}
    }
}
