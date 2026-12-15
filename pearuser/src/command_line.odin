package pearuser

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "history"
import "terminal"
import "host"

// A one-line textbox in place of a bar, typed in until enter, escape or a click away.
// (hole host-command-line :tags (extract pearuser pome) :sev gap) Field, the history file and command_line_draw take ^Pearuser; the host holds them and draws the line into a rect the app gives, bash runs staying pearuser's; the Lua group command_line moves to the global host with it.
Field :: struct {
    typing: bool,
    text:   [1024]u8,
    length: int,
}

// Takes the keys, text already in it.
field_open :: proc(pearuser: ^Pearuser, field: ^Field, text: string) {
    field.typing = true
    mu.set_focus(pearuser.ctx, mu.get_id(pearuser.ctx, uintptr(&field.text)))
    field_set(pearuser, field, text)
}

// The text, the cursor at its end and nothing selected.
field_set :: proc(pearuser: ^Pearuser, field: ^Field, text: string) {
    field.length = copy(field.text[:], text)
    state := &pearuser.ctx.textbox_state
    state.id = u64(mu.get_id(pearuser.ctx, uintptr(&field.text)))
    state.selection = {field.length, field.length}
}

// The text, trimmed, once enter is pressed. Enter and escape go no further than the field.
field_draw :: proc(pearuser: ^Pearuser, field: ^Field, rect: mu.Rect) -> (typed: string, entered: bool) {
    ctx := pearuser.ctx
    id := mu.get_id(ctx, uintptr(&field.text))
    result := mu.textbox_raw(ctx, field.text[:], &field.length, id, rect)
    if .SUBMIT in result {
        ui.navigation_take(pearuser, .ENTER)
        field.typing = false
        return strings.trim_space(string(field.text[:field.length])), true
    }
    if ui.navigation_presses(pearuser)[.ESCAPE] > 0 {
        ui.navigation_take(pearuser, .ESCAPE)
        field.typing = false
    }
    if ctx.focus_id != id {
        field.typing = false
    }
    return
}

// The bottom strip while it is typed in; enter runs it. Above it, the lines run before while it is
// empty or holds one of them, else pearline's candidates for the last word.
command_line_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    field := &pearuser.command_line
    text := string(field.text[:field.length])
    completion := &pearuser.command_line_completion
    if history_lines := pearuser.command_line_history[:]; len(history_lines) > 0 && (text == "" || slice.contains(history_lines, text)) {
        completion_fill_history(completion, history_lines)
        completion_draw(pearuser, completion, field, rect, .Above, "", "")
    } else if pearuser.settings.language == .Pearline {
        word_start := strings.last_index_byte(text, ' ') + 1
        if command_line_completion_fill(pearuser, text, word_start) {
            word := text[word_start:]
            last := word[strings.last_index_byte(word, '/') + 1:]
            completion_draw(pearuser, completion, field, rect, .Above, text[:len(text) - len(last)], last)
        }
    }
    typed, entered := field_draw(pearuser, field, rect)
    if !field.typing {
        completion_clear(&pearuser.command_line_completion)
    }
    if entered {
        command_line_history_add(pearuser, typed)
        command_line_run(pearuser, typed)
    }
}

// The history file's lines. Unless it can be read, nothing is written over it and the lines run
// are kept only until quit.
command_line_history_open :: proc(pearuser: ^Pearuser) {
    path, found := history.path()
    if !found {
        host.say(pearuser, "no XDG_STATE_HOME or HOME, so the command line's history is kept only until quit")
        pearuser.command_line_history = make([dynamic]string)
        return
    }
    lines, problem := history.read(path)
    pearuser.command_line_history = lines
    if problem != nil {
        host.say(pearuser, fmt.tprintf("the command line's history is kept only until quit, %s cannot be read: %s", path, os.error_string(problem)))
        return
    }
    pearuser.history_path = ui.path_of(path)
}

// (hole history-two-runs :tags pearuser :sev polish) two runs each write their own lines over the file, so the last to run a line drops the other's since it started.
@(private = "file")
command_line_history_add :: proc(pearuser: ^Pearuser, line: string) {
    history.add(&pearuser.command_line_history, line)
    held, kept := &pearuser.history_path.?
    if !kept {
        return
    }
    path := ui.path_string(held)
    problem := os.make_directory_all(os.dir(path), os.perm(0o700))
    if problem == nil || problem == .Exist {
        problem = ui.file_replace_with_string(path, history.text(pearuser.command_line_history[:]))
    }
    if problem != nil {
        host.say(pearuser, fmt.tprintf("the command line's history was not saved to %s: %s", path, os.error_string(problem)))
    }
}

// What the last word, from word_start, can be: an op's or a program's name when it starts a step, a shorthand
// when it starts with %, a path when it has a slash (/) or starts with a tilde (~), resolved as
// line_path_resolve does.
@(private = "file")
command_line_completion_fill :: proc(pearuser: ^Pearuser, text: string, word_start: int) -> bool {
    completion := &pearuser.command_line_completion
    word := text[word_start:]
    before := strings.trim_right_space(text[:word_start])
    switch {
    case before == "" || strings.has_suffix(before, "|") || strings.has_suffix(before, "&&") || strings.has_suffix(before, ";"):
        completion_fill_names(pearuser, completion, .Ops_And_Programs)
    case strings.has_prefix(word, "%"):
        completion_fill_names(pearuser, completion, .Shorthands)
    case strings.contains(word, "/") || strings.has_prefix(word, "~"):
        folder_part := word[:strings.last_index_byte(word, '/') + 1]
        last := word[len(folder_part):]
        completion_fill_folder(completion, host.line_path_resolve(pearuser, folder_part), strings.has_prefix(last, "."))
    case:
        return false
    }
    return true
}

BASH_SHOW_AFTER :: 500 * time.Millisecond

// A pearline line or bash, as config says. Bash runs in the workspace terminal; if it is still
// busy after BASH_SHOW_AFTER, it is shown.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
    switch pearuser.settings.language {
    case .Pearline:
        host.line_start(pearuser, line)
    case .Bash:
        if refusal, refused := terminal.run(&pearuser.workspace_terminal, line).?; refused {
            host.say(pearuser, fmt.tprintf("the workspace terminal cannot run it: %s", terminal.REFUSAL_TEXTS[refusal]))
            return
        }
        ui.timer_set(&pearuser.bash_check, BASH_SHOW_AFTER)
    }
}

// Once the bash run has had its time, the workspace terminal is shown if it is still busy.
bash_check_take :: proc(pearuser: ^Pearuser) {
    if !ui.timer_take(&pearuser.bash_check) {
        return
    }
    if terminal.busy(&pearuser.workspace_terminal) {
        pearuser.shown = Workspace_Terminal{}
    }
}
