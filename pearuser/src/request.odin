// pearuser as a file dialog (decision 39): dialog's ask, and the name row and filter around it.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "dialog"
import "listing"
import "host"

// The file dialog pearuser answers.
Request :: struct {
    ask:        dialog.Ask,
    name:       host.Field,  // a save's name row
    name_asked: bool,  // the name row takes the keys at the first frame
}

NOT_ANSWERING :: "pearuser is not answering a file dialog"

// Opens the folder the dialog starts in, and gives the window the ask's title and parent.
request_start :: proc(pearuser: ^Pearuser, ask: dialog.Ask) {
    request := Request{ask = ask, name_asked = ask.kind == .Save}
    request.name.length = copy(request.name.text[:], ask.name)
    pearuser.request = request
    pearuser.title = ask.title
    pearuser.parent = ask.parent
    append(&pearuser.opening, ask.folder.? or_else ui.path_string(&pearuser.workspace))
}

// The shown filter's globs, which every listing hides the other files by.
request_globs :: proc(pearuser: ^Pearuser) -> Maybe([]string) {
    request, answering := &pearuser.request.?
    if !answering {
        return nil
    }
    return dialog.globs(&request.ask)
}

request_filter_next :: proc(pearuser: ^Pearuser) -> (problem: string, moved: bool) {
    request, answering := &pearuser.request.?
    if !answering {
        return NOT_ANSWERING, false
    }
    return dialog.filter_next(&request.ask)
}

// Checks paths against what was asked. A save over a file that is there asks first; then, or
// else, the answer is published and pearuser quits.
request_answer :: proc(pearuser: ^Pearuser, paths: []string) -> (problem: string, answered: bool) {
    request, answering := &pearuser.request.?
    if !answering {
        return NOT_ANSWERING, false
    }
    if refusal, checked := dialog.check(&request.ask, paths); !checked {
        return refusal, false
    }
    if request.ask.kind == .Save && os.exists(paths[0]) {
        if popup_refused(pearuser) {
            return "answer the popup first", false
        }
        pearuser.question = Replace_Question{ui.path_of(paths[0])}
        return "", true
    }
    return request_publish(pearuser, paths)
}

// Sends the answer as checked, and quits.
request_publish :: proc(pearuser: ^Pearuser, paths: []string) -> (problem: string, answered: bool) {
    request, _ := &pearuser.request.?
    if refusal, published := dialog.publish(&request.ask, paths); !published {
        return refusal, false
    }
    ui.quit(pearuser)
    return "", true
}

// Publishes the cancel and quits. Closing the window cancels by the will.
request_cancel :: proc(pearuser: ^Pearuser) -> (problem: string, cancelled: bool) {
    request, answering := &pearuser.request.?
    if !answering {
        return NOT_ANSWERING, false
    }
    dialog.cancel(&request.ask)
    ui.quit(pearuser)
    return "", true
}

// A save's name row, above the bottom strip.
request_row_shown :: proc(pearuser: ^Pearuser) -> bool {
    request, answering := pearuser.request.?
    return answering && request.ask.kind == .Save
}

// Whether the name row has the keys.
request_name_typing :: proc(pearuser: ^Pearuser) -> bool {
    return request_row_shown(pearuser) && pearuser.request.?.name.typing
}

// The name row takes the keys, its stem selected.
request_name_type :: proc(pearuser: ^Pearuser) -> (problem: string, typing: bool) {
    if !request_row_shown(pearuser) {
        return "pearuser is not answering a save dialog", false
    }
    request, _ := &pearuser.request.?
    name_field := &request.name
    id := mu.get_id(pearuser.ctx, uintptr(&name_field.text))
    mu.set_focus(pearuser.ctx, id)
    name := string(name_field.text[:name_field.length])
    stem := len(name) - len(filepath.ext(name))
    state := &pearuser.ctx.textbox_state
    state.id = u64(id)
    state.selection = {stem == 0 ? len(name) : stem, 0}
    name_field.typing = true
    return "", true
}

// A click on a file in a save puts its name in the row.
request_name_take :: proc(pearuser: ^Pearuser, shown: ^listing.Listing) {
    ctx := pearuser.ctx
    if !request_row_shown(pearuser) || .LEFT not_in ctx.mouse_pressed_bits || !mu.rect_overlaps_vec2(pearuser.area_drawn, ctx.mouse_pos) {
        return
    }
    if path, found := listing.cursor_path(shown); found && !os.is_dir(path) {
        request, _ := &pearuser.request.?
        name_field := &request.name
        name_field.length = copy(name_field.text[:], filepath.base(path))
    }
}

// Above the bottom strip in a save: `name`, the name, the folder it goes in, and the shown
// filter. Enter answers the name in the shown tab's folder.
// (hole dialog-name-complete :tags pearuser :sev polish) the name row does not complete against the shown folder with the path bar's matcher, as decision 39 says.
request_row_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    request, _ := &pearuser.request.?
    ctx := pearuser.ctx
    if request.name_asked {
        request.name_asked = false
        request_name_type(pearuser)
    }
    folder := line_folder(pearuser)
    left := request_filter_draw(pearuser, rect)
    folder_label := ui.label_cut(fmt.tprintf("in %s", host.home_shorten(folder)), int(left.w) / 3)
    folder_width := i32(ui.text_width(nil, folder_label))
    mu.draw_text(ctx, nil, "name", {left.x + 1, left.y}, ctx.style.colors[.TEXT])
    field_rect := mu.Rect{left.x + 6, left.y, max(left.w - 6 - folder_width - 1, 1), 1}
    mu.draw_text(ctx, nil, folder_label, {field_rect.x + field_rect.w + 1, left.y}, ctx.style.colors[.TEXT])
    id := mu.get_id(ctx, uintptr(&request.name.text))
    request.name.typing = ctx.focus_id == id
    typed, entered := host.field_draw(pearuser, &request.name, field_rect)
    if ctx.focus_id == id && !request.name.typing {
        mu.set_focus(ctx, 0)  // enter or escape ended it
    }
    if !entered {
        return
    }
    if typed == "" {
        host.say(pearuser, "type a name to save as")
        return
    }
    if problem, answered := request_answer(pearuser, {host.path_resolve(typed, folder)}); !answered {
        host.say(pearuser, problem)
    }
}

// The shown filter as [name] at rect's right end, when the dialog has filters; a click shows the
// next. The rest of rect is left.
request_filter_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) -> (left: mu.Rect) {
    request, answering := pearuser.request.?
    if !answering {
        return rect
    }
    shown, filtered := request.ask.filter_shown.?
    if !filtered {
        return rect
    }
    ctx := pearuser.ctx
    label := fmt.tprintf("[%s]", request.ask.filters[shown].name)
    width := i32(ui.text_width(nil, label))
    filter_rect := mu.Rect{rect.x + rect.w - width - 1, rect.y, width, 1}
    mu.draw_text(ctx, nil, label, {filter_rect.x, filter_rect.y}, ctx.style.colors[.TEXT])
    if .LEFT in ctx.mouse_pressed_bits && mu.rect_overlaps_vec2(filter_rect, ctx.mouse_pos) {
        request_filter_next(pearuser)
    }
    return {rect.x, rect.y, max(rect.w - width - 2, 1), rect.h}
}

kippsrv_socket :: proc() -> string {
    return fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
}
