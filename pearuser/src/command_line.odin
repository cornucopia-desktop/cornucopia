package pearuser

import "core:fmt"
import "core:strings"
import "core:thread"
import "core:time"
import ui "figlibs:libsc2ui/src"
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

// The bottom strip while it is typed in; enter runs it. Above it, pearline's candidates for the
// last word.
command_line_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    field := &pearuser.command_line
    if pearuser.configuration.language == .Pearline {
        text := string(field.text[:field.length])
        word_start := strings.last_index_byte(text, ' ') + 1
        completion := &pearuser.command_line_completion
        if completion_stepping(completion, text) || command_line_completion_fill(pearuser, text, word_start) {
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
        command_line_run(pearuser, typed)
    }
}

// What the last word, from word_start, can be: the first word a source; a word with a slash (/) or
// starting with a tilde (~) a path, resolved as line_path_resolve does; any other word a place.
// Nothing inside an open |step| or ?gate?.
// (hole op-completion :tags lines :needs (pearline shipped-ops) :sev gap) the first word completes sources and places, not op names; a %word completes nothing; no description shows.
@(private = "file")
command_line_completion_fill :: proc(pearuser: ^Pearuser, text: string, word_start: int) -> bool {
    completion := &pearuser.command_line_completion
    if strings.count(text, "|") % 2 == 1 || strings.count(text, "?") % 2 == 1 {
        return false
    }
    word := text[word_start:]
    switch {
    case word_start == 0:
        completion_fill_names(completion, .Sources)
    case strings.contains(word, "/") || strings.has_prefix(word, "~"):
        folder_part := word[:strings.last_index_byte(word, '/') + 1]
        last := word[len(folder_part):]
        folder, _, resolved := line_path_resolve(pearuser, folder_part)
        if !resolved {
            return false
        }
        completion_fill_folder(completion, folder, strings.has_prefix(last, "."))
    case:
        completion_fill_names(completion, .Places)
    }
    return true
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
