// The popup: one question at a time, which takes every key until it is answered (decision 29).
package pearuser

import "core:fmt"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "terminal"

Question :: union {
    Password_Question,
    Size_Question,
    Index_Question,
    Paste_Question,
    Replace_Question,
}

// An archive's password; once given, what asked is tried again.
Password_Question :: struct {
    archive: string,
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
    from: string,
}

Extraction_Retry :: struct {
    path: string,
}

// A line waiting on a copy or extract out of the archive; the work runs again.
Step_Retry :: struct {
    waiting: ^Waiting,
}

// A file past EXTRACTION_WARNING bytes; yes extracts it.
Size_Question :: struct {
    archive, path: string,
    size:          u64,
}

// A folder past (pick :warning); yes indexes it and shows the picker.
Index_Question :: struct {
    folder: string,
    picker: ^Picker,
}

// A paste a terminal held back, as it would run as typed; yes sends it.
Paste_Question :: struct {
    place: Terminal_Place,
    bytes: []u8,
}

// A file dialog's save over a file that is there; yes answers it.
Replace_Question :: struct {
    path: string,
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
popup_up :: proc(pearuser: ^Pearuser) -> bool {
    return pearuser.question != nil || pearuser.picker != nil || pearuser.find != nil
}

// popup_up, and the status says so.
popup_refused :: proc(pearuser: ^Pearuser) -> bool {
    if popup_up(pearuser) {
        say(pearuser, "answer the popup first")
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
    name := filepath.base(question.archive)
    asked := fmt.tprintf(question.wrong ? "wrong password for %s" : "%s needs a password", name)
    ui.popup_begin(pearuser, "question", max(ctx.text_width(nil, asked), QUESTION_COLUMNS), 2)
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, asked)
    given := ui.secret_field(pearuser, &question.secret)
    ui.popup_end(pearuser)
    if given {
        password_keep(pearuser, question.archive, ui.secret_text(&question.secret))
        switch retry in question.retry {
        case Read_Retry:
            archive_open(pearuser, retry.tab, retry.from, question.archive)
        case Extraction_Retry:
            extraction_start(pearuser, question.archive, retry.path)
        case Step_Retry:
            waiting_restart(pearuser, retry.waiting)
        }
        question_end(pearuser)
    } else if ui.navigation_presses(pearuser)[.ESCAPE] > 0 {
        say(pearuser, fmt.tprintf("no password given for %s", name))
        if retry, is_step := question.retry.(Step_Retry); is_step {
            line_drop(pearuser, retry.waiting.line)
            waiting_free(retry.waiting)
        }
        question_end(pearuser)
    }
}

@(private = "file")
size_question_draw :: proc(pearuser: ^Pearuser, question: ^Size_Question) {
    switch yes_no_draw(pearuser, fmt.tprintf("%s is %d MB. Extract it?", filepath.base(question.path), question.size / 1_000_000)) {
    case .Yes:
        extraction_start(pearuser, question.archive, question.path)
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
index_question_draw :: proc(pearuser: ^Pearuser, question: ^Index_Question) {
    asked := fmt.tprintf("indexing %s would take over %d MB. Index it?", question.folder, pearuser.configuration.pick_warning)
    switch yes_no_draw(pearuser, asked) {
    case .Yes:
        picker_show(pearuser, question.picker, question.folder)
        question.picker = nil  // shown or freed by picker_show
        question_end(pearuser)
    case .No:
        question_end(pearuser)
    case .Unanswered:
    }
}

@(private = "file")
replace_question_draw :: proc(pearuser: ^Pearuser, question: ^Replace_Question) {
    switch yes_no_draw(pearuser, fmt.tprintf("%s is there. Replace it?", filepath.base(question.path))) {
    case .Yes:
        if problem, answered := request_publish(pearuser, {question.path}); !answered {
            say(pearuser, problem)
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
            say(pearuser, "not pasted: its terminal has closed")
        } else if refusal, refused := terminal.paste_unsafe(shell, question.bytes).?; refused {
            say(pearuser, fmt.tprintf("not pasted: %s", terminal.REFUSAL_TEXTS[refusal]))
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
    switch &question in pearuser.question {
    // (hole path-fixed) each question clones its archive, path and folder; Paths, and question_end loses its deletes.
    case Password_Question:
        ui.secret_forget(&question.secret)
        delete(question.archive)
        switch retry in question.retry {
        case Read_Retry:
            delete(retry.from)
        case Extraction_Retry:
            delete(retry.path)
        case Step_Retry:  // running again, or ended when refused
        }
    case Size_Question:
        delete(question.archive)
        delete(question.path)
    case Paste_Question:
        delete(question.bytes)
    case Replace_Question:
        delete(question.path)
    case Index_Question:
        delete(question.folder)
        if question.picker != nil {
            line_drop(pearuser, question.picker.line)
            picker_free(question.picker)
        }
    }
    pearuser.question = nil
}
