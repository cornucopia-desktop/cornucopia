// The host's popups: one at a time, each taking every key until it is answered (decision 29).
package host

import "core:fmt"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

QUESTION_COLUMNS :: 40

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
    return asked || host.picker != nil || host.find != nil || host.hooks.question_up(host)
}

// The index question and the picker, while one is up; nothing under it gets this frame's keys.
popups_draw :: proc(host: ^Host) {
    if question, asked := &host.index_asked.?; asked {
        index_question_draw(host, question)
        ui.input_take(host)
    }
    picker_draw(host)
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
