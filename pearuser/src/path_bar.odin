package pearuser

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "host"

TYPING_COLUMNS :: 4  // always empty at the right end; a click there types the path

Path_Bar :: struct {
    scroll:     i32,  // columns the buttons sit right of showing their end
    field:      host.Field,
    completion: host.Completion,
}

// The shown tab's path as text, each folder in it a button under the mouse; the workspace terminal's is the workspace.
// Longer than the bar, it shows its end and scrolls. An unsaved file's name is in the warning tone,
// a * after it.
path_bar_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    bar := &pearuser.path_bar
    ctx := pearuser.ctx
    if bar.field.typing {
        path_typing_draw(pearuser, rect)
        return
    }
    path := shown_path(pearuser)
    rooted := strings.has_prefix(path, "/")
    folders := strings.split(strings.trim_prefix(path, "/"), "/", context.temp_allocator)
    labels := make([dynamic]string, context.temp_allocator)
    if rooted {
        append(&labels, "/")
    }
    for folder in folders {
        if folder != "" {
            append(&labels, folder)
        }
    }
    last_ink := ctx.style.colors[.TEXT]
    if slice.contains(unsaved_paths(pearuser), path) && len(labels) > 0 {
        labels[len(labels) - 1] = strings.concatenate({labels[len(labels) - 1], "*"}, context.temp_allocator)
        last_ink = ui.color(ui.palette(pearuser)[0xA])
    }
    total: i32
    for label, index in labels {
        total += ui.text_width(nil, label) + (slash_before(rooted, index) ? 1 : 0)
    }
    room := rect.w - TYPING_COLUMNS
    if mu.mouse_over(ctx, rect) {
        bar.scroll += ctx.scroll_delta.y
        ctx.scroll_delta.y = 0
    }
    overflow := max(total - room, 0)
    bar.scroll = clamp(bar.scroll, 0, overflow)
    left := rect.x - overflow + bar.scroll
    mu.push_clip_rect(ctx, {rect.x, rect.y, room, 1})
    for label, index in labels {
        if slash_before(rooted, index) {
            mu.draw_text(ctx, nil, "/", {left, rect.y}, ctx.style.colors[.TEXT])
            left += 1
        }
        columns := ui.text_width(nil, label)
        if index == len(labels) - 1 {
            mu.draw_text(ctx, nil, label, {left, rect.y}, last_ink)
        } else {
            mu.layout_set_next(ctx, {left, rect.y, columns, 1}, false)
            mu.push_id(ctx, uintptr(index))
            if .SUBMIT in ui.plain_button(pearuser, label) {
                path_go(pearuser, path_cut(path, index + (rooted ? 0 : 1)))
            }
            mu.pop_id(ctx)
        }
        left += columns
    }
    mu.pop_clip_rect(ctx)
    used := min(total, room)
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, {rect.x + used, rect.y, rect.w - used, 1}) {
        path_bar_type(pearuser)
    }
}

// The shown path, typed in from its end.
path_bar_type :: proc(pearuser: ^Pearuser) {
    host.field_open(pearuser, &pearuser.path_bar.field, shown_path(pearuser))
}

// Enter goes there: ~ is home, a relative path is under the shown folder. Below it, the entries
// of the typed folder that match its last part; hidden ones once that starts with a period (.).
@(private = "file")
path_typing_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    bar := &pearuser.path_bar
    base := shown_path(pearuser)
    base = os.is_dir(base) ? base : filepath.dir(base)
    text := string(bar.field.text[:bar.field.length])
    slash := strings.last_index_byte(text, '/')
    folder_part, last := text[:slash + 1], text[slash + 1:]
    host.completion_fill_folder(&bar.completion, host.path_resolve(folder_part, base), strings.has_prefix(last, "."))
    host.completion_draw(pearuser, &bar.completion, &bar.field, rect, .Below, folder_part, last)
    typed, entered := host.field_draw(pearuser, &bar.field, rect)
    if !bar.field.typing {
        host.completion_clear(&bar.completion)
    }
    if entered {
        path_go(pearuser, host.path_resolve(typed, base))
    }
}

// The root's own / stands for the first.
@(private = "file")
slash_before :: proc(rooted: bool, index: int) -> bool {
    return index > 0 && !(rooted && index == 1)
}

// The path up to and including its folder at depth (the root is 0).
@(private = "file")
path_cut :: proc(path: string, depth: int) -> string {
    if depth == 0 {
        return "/"
    }
    slashes := 0
    for character, index in path {
        if character == '/' && index > 0 {
            slashes += 1
            if slashes == depth {
                return path[:index]
            }
        }
    }
    return path
}

// A folder as folder_open takes it; a file opens a tab.
@(private = "file")
path_go :: proc(pearuser: ^Pearuser, path: string) {
    if os.is_dir(path) {
        folder_open(pearuser, path)
        return
    }
    tab_open(pearuser, path)
}

@(private = "file")
shown_path :: proc(pearuser: ^Pearuser) -> string {
    switch index in pearuser.shown {
    case Workspace_Terminal:
        return ui.path_string(&pearuser.workspace)
    case Tab_Index:
        path, _ := tab_path(&pearuser.tabs[index])
        return path
    }
    return ""
}
