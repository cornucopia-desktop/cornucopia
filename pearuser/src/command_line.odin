package pearuser

import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"

// The bottom strip while it is typed in; otherwise it shows the status.
Command_Line :: struct {
    typing: bool,
    text:   [1024]u8,
    length: int,
}

// Takes the keys, text already in it.
command_line_open :: proc(pearuser: ^Pearuser, text: string) {
    line := &pearuser.command_line
    line.length = copy(line.text[:], text)
    line.typing = true
    mu.set_focus(pearuser.ctx, mu.get_id(pearuser.ctx, uintptr(&line.text)))
}

// Enter runs it; escape or a click away gives the status back.
command_line_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    line := &pearuser.command_line
    ctx := pearuser.ctx
    id := mu.get_id(ctx, uintptr(&line.text))
    result := mu.textbox_raw(ctx, line.text[:], &line.length, id, rect)
    if .SUBMIT in result {
        line.typing = false
        command_line_run(pearuser, strings.trim_space(string(line.text[:line.length])))
    } else if ui.navigation_presses(pearuser)[.ESCAPE] > 0 || ctx.focus_id != id {
        line.typing = false
    }
}

// A pearuser line or bash, as config says. Bash runs in t0; if t0 is still busy after 500ms, t0
// is shown.
// (hole command-line :tags pearuser :sev gap) bash typed does not reach t0.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
    switch pearuser.configuration.language {
    case .Pearline:
        line_parse_run(pearuser, line)
    case .Bash:
        say(pearuser, "bash does not reach t0 yet")
    }
}
