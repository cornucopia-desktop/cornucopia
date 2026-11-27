package pearuser

import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import "listing"

TYPING_COLUMNS :: 4  // always empty at the right end; a click there types the path

Path_Bar :: struct {
    scroll: i32,  // columns the buttons sit right of showing their end
    typing: bool,
    text:   [1024]u8,
    length: int,
}

// The shown tab's path, a button per folder; t0's is the workspace. Longer than the bar, it shows
// its end and scrolls.
path_bar_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    bar := &pearuser.path_bar
    ctx := pearuser.ctx
    if bar.typing {
        path_typing_draw(pearuser, rect)
        return
    }
    path := shown_path(pearuser)
    folders := strings.split(strings.trim_prefix(path, "/"), "/", context.temp_allocator)
    labels := make([dynamic]string, context.temp_allocator)
    if strings.has_prefix(path, "/") {
        append(&labels, "/")
    }
    for folder in folders {
        if folder != "" {
            append(&labels, folder)
        }
    }
    total: i32
    for label in labels {
        total += ui.text_width(nil, label) + 3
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
        columns := ui.text_width(nil, label) + 2
        mu.layout_set_next(ctx, {left, rect.y, columns, 1}, false)
        mu.push_id(ctx, uintptr(index))
        last := index == len(labels) - 1
        if .SUBMIT in ui.text_button(pearuser, label, lit = last) && !last {
            path_go(pearuser, path_cut(path, index + (labels[0] == "/" ? 0 : 1)))
        }
        mu.pop_id(ctx)
        left += columns + 1
    }
    mu.pop_clip_rect(ctx)
    used := min(total, room)
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, {rect.x + used, rect.y, rect.w - used, 1}) {
        bar.length = copy(bar.text[:], path)
        bar.typing = true
        mu.set_focus(ctx, mu.get_id(ctx, uintptr(&bar.text)))
    }
}

// Enter goes there; escape or a click away gives the buttons back.
@(private = "file")
path_typing_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    bar := &pearuser.path_bar
    ctx := pearuser.ctx
    id := mu.get_id(ctx, uintptr(&bar.text))
    result := mu.textbox_raw(ctx, bar.text[:], &bar.length, id, rect)
    if .SUBMIT in result {
        bar.typing = false
        typed := strings.trim_space(string(bar.text[:bar.length]))
        if strings.has_prefix(typed, "~") {
            typed = strings.concatenate({os.get_env("HOME", context.temp_allocator), typed[1:]}, context.temp_allocator)
        } else if !filepath.is_abs(typed) {
            base := shown_path(pearuser)
            base = os.is_dir(base) ? base : filepath.dir(base)
            typed = filepath.join({base, typed}, context.temp_allocator) or_else typed
        }
        path_go(pearuser, typed)
    } else if ui.navigation_presses(pearuser)[.ESCAPE] > 0 || ctx.focus_id != id {
        bar.typing = false
    }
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

// A listing goes there itself; any other tab opens a new one.
@(private = "file")
path_go :: proc(pearuser: ^Pearuser, path: string) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab && os.is_dir(path) {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            listing.open(shown, path)
            return
        }
    }
    tab_open(pearuser, path)
}

@(private = "file")
shown_path :: proc(pearuser: ^Pearuser) -> string {
    switch index in pearuser.shown {
    case T0:
        return pearuser.workspace
    case Tab_Index:
        path, _ := tab_path(&pearuser.tabs[index])
        return path
    }
    return ""
}
