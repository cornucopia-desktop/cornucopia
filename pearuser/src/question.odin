// The popup: one question at a time, which takes every key until it is answered (decision 29).
package pearuser

import "core:fmt"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "terminal"
import "host"

Question :: union {
    Password_Question,
    Size_Question,
    Index_Question,
    Paste_Question,
    Replace_Question,
}

// An archive's password; once given, what asked is tried again.
Password_Question :: struct {
    archive: ui.Path,
    wrong:   bool,  // the last one given was refused
    secret:  ui.Secret,
    retry:   Retry,
}

Retry :: union #no_nil {
    Read_Retry,
    Extraction_Retry,
    Step_Retry,
}

Read_Retry :: struct {
    tab:  Tab_Number,
    from: ui.Path,
}

Extraction_Retry :: struct {
    path: ui.Path,
}

// A line waiting on a copy or extract out of the archive; the work runs again.
Step_Retry :: struct {
    waiting: ^File_Waiting,
}

// A file past EXTRACTION_WARNING bytes; yes extracts it.
Size_Question :: struct {
    archive, path: ui.Path,
    size:          u64,
}

// A folder past (pick :warning); yes indexes it and shows the picker.
Index_Question :: struct {
    folder: ui.Path,
    picker: ^Picker,
}

// A paste a terminal held back, as it would run as typed; yes sends it.
Paste_Question :: struct {
    place: Terminal_Place,
    bytes: []u8,
}

// A file dialog's save over a file that is there; yes answers it.
Replace_Question :: struct {
    path: ui.Path,
}

// A terminal by what holds it, since tabs move while the question is up.
Terminal_Place :: union #no_nil {
    Workspace_Terminal,
    Tab_Number,
}

QUESTION_COLUMNS :: 40

// Asks before bytes are pasted; they are the question's.
paste_ask :: proc(pearuser: ^Pearuser, place: Terminal_Place, bytes: []u8) {
    if popup_refused(pearuser) {
        delete(bytes)
        return
    }
    pearuser.question = Paste_Question{place, bytes}
}

// A question or the picker; one at a time.
// (hole host-popups :tags (extract pearuser pome) :sev gap) picker, find, finder and popup_up take ^Pearuser; the host holds them and an app hook for its own questions, Index_Question moving with the picker and password, size, paste and replace staying pearuser's.
popup_up :: proc(pearuser: ^Pearuser) -> bool {
    return pearuser.question != nil || pearuser.picker != nil || pearuser.find != nil
}

// popup_up, and the status says so.
popup_refused :: proc(pearuser: ^Pearuser) -> bool {
    if popup_up(pearuser) {
        host.say(pearuser, "answer the popup first")
        return true
    }
    return false
}

// The popup, while a question is up; nothing under it gets this frame's keys.
question_draw :: proc(pearuser: ^Pearuser) {
    switch &question in pearuser.question {
    case Password_Question:
        password_question_draw(pearuser, &question)
    case Size_Question:
        size_question_draw(pearuser, &question)
    case Index_Question:
        index_question_draw(pearuser, &question)
    case Paste_Question:
        paste_question_draw(pearuser, &question)
    case Replace_Question:
        replace_question_draw(pearuser, &question)
    case:
        return
    }
    ui.input_take(pearuser)
}

@(private = "file")
password_question_draw :: proc(pearuser: ^Pearuser, question: ^Password_Question) {
    ctx := pearuser.ctx
    archive_path := ui.path_string(&question.archive)
    name := filepath.base(archive_path)
    asked := fmt.tprintf(question.wrong ? "wrong password for %s" : "%s needs a password", name)
    ui.popup_begin(pearuser, "question", max(ctx.text_width(nil, asked), QUESTION_COLUMNS), 2)
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, asked)
    given := ui.secret_field(pearuser, &question.secret)
    ui.popup_end(pearuser)
    if given {
        password_keep(pearuser, archive_path, ui.secret_text(&question.secret))
        switch &retry in question.retry {
        case Read_Retry:
            archive_open(pearuser, retry.tab, ui.path_string(&retry.from), archive_path)
        case Extraction_Retry:
            extraction_start(pearuser, archive_path, ui.path_string(&retry.path))
        case Step_Retry:
            file_waiting_restart(pearuser, retry.waiting)
        }
        question_end(pearuser)
    } else if ui.navigation_presses(pearuser)[.ESCAPE] > 0 {
        host.say(pearuser, fmt.tprintf("no password given for %s", name))
        if retry, is_step := question.retry.(Step_Retry); is_step {
            host.line_drop(pearuser, retry.waiting.line)
            file_waiting_free(pearuser, retry.waiting)
        }
        question_end(pearuser)
    }
}

@(private = "file")
size_question_draw :: proc(pearuser: ^Pearuser, question: ^Size_Question) {
    path := ui.path_string(&question.path)
    switch yes_no_draw(pearuser, fmt.tprintf("%s is %d MB. Extract it?", filepath.base(path), question.size / 1_000_000)) {
    case .Yes:
        extraction_start(pearuser, ui.path_string(&question.archive), path)
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
index_question_draw :: proc(pearuser: ^Pearuser, question: ^Index_Question) {
    folder := ui.path_string(&question.folder)
    asked := fmt.tprintf("indexing %s would take over %d MB. Index it?", folder, pearuser.configuration.pick_warning)
    switch yes_no_draw(pearuser, asked) {
    case .Yes:
        picker_show(pearuser, question.picker, folder)
        question.picker = nil  // shown or freed by picker_show
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
replace_question_draw :: proc(pearuser: ^Pearuser, question: ^Replace_Question) {
    path := ui.path_string(&question.path)
    switch yes_no_draw(pearuser, fmt.tprintf("%s is there. Replace it?", filepath.base(path))) {
    case .Yes:
        if problem, answered := request_publish(pearuser, {path}); !answered {
            host.say(pearuser, problem)
        }
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
paste_question_draw :: proc(pearuser: ^Pearuser, question: ^Paste_Question) {
    switch yes_no_draw(pearuser, "the paste holds a line end, so it would run as typed. Paste it?") {
    case .Yes:
        shell, open := terminal_placed(pearuser, question.place)
        if !open {
            host.say(pearuser, "not pasted: its terminal has closed")
        } else if refusal, refused := terminal.paste_unsafe(shell, question.bytes).?; refused {
            host.say(pearuser, fmt.tprintf("not pasted: %s", terminal.REFUSAL_TEXTS[refusal]))
        }
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
terminal_placed :: proc(pearuser: ^Pearuser, place: Terminal_Place) -> (shell: ^terminal.Terminal, open: bool) {
    switch number in place {
    case Workspace_Terminal:
        return &pearuser.workspace_terminal, true
    case Tab_Number:
        index := tab_numbered(pearuser, number) or_return
        shell, open = &pearuser.tabs[index].body.(terminal.Terminal)
    }
    return
}

@(private = "file")
Answer :: enum {
    Unanswered,
    Yes,
    No,
}

// asked over yes and no buttons; enter is yes, escape no.
@(private = "file")
yes_no_draw :: proc(pearuser: ^Pearuser, asked: string) -> Answer {
    ctx := pearuser.ctx
    ui.popup_begin(pearuser, "question", max(ctx.text_width(nil, asked), QUESTION_COLUMNS), 2)
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, asked)
    mu.layout_row(ctx, {6, 6}, 1)
    yes := .SUBMIT in mu.button(ctx, "yes")
    no := .SUBMIT in mu.button(ctx, "no")
    ui.popup_end(pearuser)
    presses := ui.navigation_presses(pearuser)
    switch {
    case yes || presses[.ENTER] > 0:
        return .Yes
    case no || presses[.ESCAPE] > 0:
        return .No
    }
    return .Unanswered
}

@(private = "file")
question_end :: proc(pearuser: ^Pearuser) {
    #partial switch &question in pearuser.question {
    case Password_Question:
        ui.secret_forget(&question.secret)
    case Paste_Question:
        delete(question.bytes)
    case Index_Question:
        if question.picker != nil {
            host.line_drop(pearuser, question.picker.line)
            picker_free(question.picker)
        }
    }
    pearuser.question = nil
}
