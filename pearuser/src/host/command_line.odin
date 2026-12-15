// The command line, and the one-line field it and the apps' other rows type in.
package host

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../history"

// A one-line textbox in place of a bar, typed in until enter, escape or a click away.
FIELD_BYTES :: 1024

Field :: struct {
    typing: bool,
    text:   [FIELD_BYTES]u8,
    length: int,
}

// Takes the keys, text already in it.
field_open :: proc(host: ^Host, field: ^Field, text: string) {
    field.typing = true
    mu.set_focus(host.ctx, mu.get_id(host.ctx, uintptr(&field.text)))
    field_set(host, field, text)
}

// The text, the cursor at its end and nothing selected.
field_set :: proc(host: ^Host, field: ^Field, text: string) {
    field.length = copy(field.text[:], text)
    state := &host.ctx.textbox_state
    state.id = u64(mu.get_id(host.ctx, uintptr(&field.text)))
    state.selection = {field.length, field.length}
}

// The text, trimmed, once enter is pressed. Enter and escape go no further than the field.
field_draw :: proc(host: ^Host, field: ^Field, rect: mu.Rect) -> (typed: string, entered: bool) {
    ctx := host.ctx
    id := mu.get_id(ctx, uintptr(&field.text))
    result := mu.textbox_raw(ctx, field.text[:], &field.length, id, rect)
    if .SUBMIT in result {
        ui.navigation_take(host, .ENTER)
        field.typing = false
        return strings.trim_space(string(field.text[:field.length])), true
    }
    if ui.navigation_presses(host)[.ESCAPE] > 0 {
        ui.navigation_take(host, .ESCAPE)
        field.typing = false
    }
    if ctx.focus_id != id {
        field.typing = false
    }
    return
}

// The bottom strip while it is typed in, in rect; the line entered, kept in the history, for the
// app to run. Above it, the lines run before while it is empty or holds one of them, else
// pearline's candidates for the last word.
command_line_draw :: proc(host: ^Host, rect: mu.Rect) -> (typed: string, entered: bool) {
    field := &host.command_line
    text := string(field.text[:field.length])
    completion := &host.command_line_completion
    if history_lines := host.command_line_history[:]; len(history_lines) > 0 && (text == "" || slice.contains(history_lines, text)) {
        completion_fill_history(completion, history_lines)
        completion_draw(host, completion, field, rect, .Above, "", "")
    } else if host.settings.language == .Pearline {
        word_start := strings.last_index_byte(text, ' ') + 1
        if command_line_completion_fill(host, text, word_start) {
            word := text[word_start:]
            last := word[strings.last_index_byte(word, '/') + 1:]
            completion_draw(host, completion, field, rect, .Above, text[:len(text) - len(last)], last)
        }
    }
    typed, entered = field_draw(host, field, rect)
    if !field.typing {
        completion_clear(&host.command_line_completion)
    }
    if entered {
        command_line_history_add(host, typed)
    }
    return
}

// The history file's lines. Unless it can be read, nothing is written over it and the lines run
// are kept only until quit.
command_line_history_open :: proc(host: ^Host) {
    path, found := history.path(host.name)
    if !found {
        say(host, "no XDG_STATE_HOME or HOME, so the command line's history is kept only until quit")
        host.command_line_history = make([dynamic]string)
        return
    }
    lines, problem := history.read(path)
    host.command_line_history = lines
    if problem != nil {
        say(host, fmt.tprintf("the command line's history is kept only until quit, %s cannot be read: %s", path, os.error_string(problem)))
        return
    }
    host.history_path = ui.path_of(path)
}

// (hole history-two-runs :tags pearuser :sev polish) two runs each write their own lines over the file, so the last to run a line drops the other's since it started.
@(private = "file")
command_line_history_add :: proc(host: ^Host, line: string) {
    history.add(&host.command_line_history, line)
    held, kept := &host.history_path.?
    if !kept {
        return
    }
    path := ui.path_string(held)
    problem := os.make_directory_all(os.dir(path), os.perm(0o700))
    if problem == nil || problem == .Exist {
        problem = ui.file_replace_with_string(path, history.text(host.command_line_history[:]))
    }
    if problem != nil {
        say(host, fmt.tprintf("the command line's history was not saved to %s: %s", path, os.error_string(problem)))
    }
}

// What the last word, from word_start, can be: an op's or a program's name when it starts a step, a shorthand
// when it starts with %, a path when it has a slash (/) or starts with a tilde (~), resolved as
// line_path_resolve does.
@(private = "file")
command_line_completion_fill :: proc(host: ^Host, text: string, word_start: int) -> bool {
    completion := &host.command_line_completion
    word := text[word_start:]
    before := strings.trim_right_space(text[:word_start])
    switch {
    case before == "" || strings.has_suffix(before, "|") || strings.has_suffix(before, "&&") || strings.has_suffix(before, ";"):
        completion_fill_names(host, completion, .Ops_And_Programs)
    case strings.has_prefix(word, "%"):
        completion_fill_names(host, completion, .Shorthands)
    case strings.contains(word, "/") || strings.has_prefix(word, "~"):
        folder_part := word[:strings.last_index_byte(word, '/') + 1]
        last := word[len(folder_part):]
        completion_fill_folder(completion, line_path_resolve(host, folder_part), strings.has_prefix(last, "."))
    case:
        return false
    }
    return true
}
