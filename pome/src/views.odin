// What the area shows: the editor's shown document, the files listing or the terminal. Each keeps
// its state while another is shown; the terminal's shell runs on.
package pome

import "core:fmt"
import "core:os"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:host"
import "pear:terminal"
import "pear:text"

View :: enum {
    Editor,
    Files,
    Terminal,
}

VIEW_NAMES := [View]string {
    .Editor   = "editor",
    .Files    = "files",
    .Terminal = "terminal",
}

// The text the area shows, if it shows one.
area_text :: proc(pome: ^Pome) -> (shown: ^text.Text, ok: bool) {
    switch pome.view {
    case .Editor:
        return document_shown(pome), pome.document_count > 0
    case .Files:
        return &pome.files.listing, pome.files.opened
    case .Terminal:
    }
    return
}

// Where the shown view is: the shown document's folder, the listing's, the shell's.
// Temp-allocated.
view_folder :: proc(pome: ^Pome) -> string {
    switch pome.view {
    case .Editor:
        if pome.document_count > 0 {
            return os.dir(ui.path_string(&document_shown(pome).path))
        }
    case .Files:
        return ui.path_string(&pome.files.listing.path)
    case .Terminal:
        if folder, started := terminal.folder(&pome.terminal); started {
            return folder
        }
    }
    return ui.path_string(&pome.workspace)
}

// The shown view's folder's workspace. Temp-allocated.
view_workspace :: proc(pome: ^Pome) -> string {
    return host.folder_workspace(pome.settings.workspace, view_folder(pome))
}

// Where a line runs: the shown document's workspace, else the shown view's folder. Temp-allocated.
line_folder :: proc(pome: ^Pome) -> string {
    return pome.view == .Editor ? view_workspace(pome) : view_folder(pome)
}

// view shown; the files listing and the shell start in the shown view's folder the first time.
// The problem, else "".
view_show :: proc(pome: ^Pome, view: View) -> string {
    switch view {
    case .Editor:
        if pome.document_count == 0 {
            return "no document is open"
        }
    case .Files:
        if !pome.files.opened {
            if problem := files_go(pome, view_folder(pome)); problem != "" {
                return problem
            }
        }
    case .Terminal:
        if !pome.terminal_opened {
            terminal.open(&pome.terminal, view_folder(pome))
            pome.terminal_opened = true
        }
    }
    pome.view = view
    return ""
}

// The terminal's shell to folder: a cd typed in, or where it starts while it has not. The
// problem, else "".
terminal_cd :: proc(pome: ^Pome, folder: string) -> string {
    refusal, refused := terminal.go(&pome.terminal, folder).?
    switch {
    case !refused:
        return ""
    case refusal == .Not_Started:
        terminal.open(&pome.terminal, folder)
        pome.terminal_opened = true
        return ""
    }
    return fmt.tprintf("the terminal stays where it is: %s", terminal.REFUSAL_TEXTS[refusal])
}

// The shell in area; when it ends, the editor or files shows again.
terminal_draw :: proc(pome: ^Pome, area: mu.Rect) {
    mu.layout_set_next(pome.ctx, area, false)
    mu.layout_begin_column(pome.ctx)
    if pasted, refused := terminal.draw(pome, &pome.terminal); refused {
        delete(pasted)
        host.say(pome, "a paste that would run as typed was not sent")
    }
    mu.layout_end_column(pome.ctx)
    if terminal.ended(&pome.terminal) {
        terminal.close(&pome.terminal)
        pome.terminal = {}
        pome.terminal_opened = false
        pome.view = pome.document_count > 0 ? .Editor : .Files
    }
}
