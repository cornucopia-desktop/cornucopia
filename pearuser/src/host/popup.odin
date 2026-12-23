// The host's popups: one at a time, each taking every key until it is answered (decision 29).
package host

import "core:fmt"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../text"

QUESTION_COLUMNS :: 40
SIDE_COLUMNS :: 60

// A folder past (pick :warning); yes indexes it and shows the picker.
Index_Question :: struct {
    folder: ui.Path,
    picker: ^Picker,
}

Answer :: enum {
    Unanswered,
    Yes,
    No,
}

// One at a time: the host's, or one of the app's.
popup_up :: proc(host: ^Host) -> bool {
    _, asked := host.index_asked.?
    return asked || host.save_asked != nil || host.reload_asked != nil || host.picker != nil || host.find != nil || host.grammars != nil || host.hooks.question_up(host)
}

// Find's and the grammars' place, on the right of area.
side_rect :: proc(area: mu.Rect) -> mu.Rect {
    columns := clamp(i32(SIDE_COLUMNS), 4, max(area.w - 1, 4))  // its shadow's column inside the area
    return {area.x + area.w - columns - 1, area.y + 1, columns, max(area.h - 2, 4)}
}

// Those that are up, the grammars' over area; nothing under one gets this frame's keys.
popups_draw :: proc(host: ^Host, area: mu.Rect) {
    if question, asked := &host.index_asked.?; asked {
        index_question_draw(host, question)
        ui.input_take(host)
    }
    if host.save_asked != nil {
        save_question_draw(host)
        ui.input_take(host)
    }
    text_disk_check(host)
    if question, asked := host.reload_asked.?; asked {
        reload_question_draw(host, question)
        ui.input_take(host)
    }
    picker_draw(host)
    grammars_draw(host, area)
}

// asked over yes and no buttons; enter is yes, escape no.
yes_no_draw :: proc(host: ^Host, asked: string) -> Answer {
    ctx := host.ctx
    ui.popup_begin(host, "question", max(ctx.text_width(nil, asked), QUESTION_COLUMNS), 2)
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, asked)
    mu.layout_row(ctx, {6, 6}, 1)
    yes := .SUBMIT in mu.button(ctx, "yes")
    no := .SUBMIT in mu.button(ctx, "no")
    ui.popup_end(host)
    presses := ui.navigation_presses(host)
    switch {
    case yes || presses[.ENTER] > 0:
        return .Yes
    case no || presses[.ESCAPE] > 0:
        return .No
    }
    return .Unanswered
}

@(private = "file")
index_question_draw :: proc(host: ^Host, question: ^Index_Question) {
    folder := ui.path_string(&question.folder)
    asked := fmt.tprintf("indexing %s would take over %d MB. Index it?", folder, host.settings.pick_warning)
    switch yes_no_draw(host, asked) {
    case .Yes:
        picker_show(host, question.picker, folder)  // shows or frees it
        host.index_asked = nil
    case .No:
        line_drop(host, question.picker.line)
        picker_free(question.picker)
        host.index_asked = nil
    case .Unanswered:
    }
}

@(private = "file")
save_question_draw :: proc(host: ^Host) {
    shown := host.save_asked
    asked := fmt.tprintf("%s changed on disk. Save over it?", ui.path_string(&shown.path))
    switch yes_no_draw(host, asked) {
    case .Yes:
        said, _ := text_write(host, shown)
        say(host, said)
        host.save_asked = nil
    case .No:
        host.save_asked = nil
    case .Unanswered:
    }
}

// No keeps the edits, and a save then writes over the file.
@(private = "file")
reload_question_draw :: proc(host: ^Host, question: Reload_Question) {
    shown := question.shown
    asked := fmt.tprintf("%s changed on disk. Reload it, dropping your edits (%d lines differ)?", ui.path_string(&shown.path), question.differing)
    switch yes_no_draw(host, asked) {
    case .Yes:
        if problem := text.reload(shown); problem != "" {
            say(host, problem)
        }
        host.reload_asked = nil
    case .No:
        text.disk_change_kept(shown)
        host.reload_asked = nil
    case .Unanswered:
    }
}
