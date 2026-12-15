// The panel right of the area: a path's name over what it holds, over its size and type. A
// folder's entries, an image's thumbnail, a text file's first lines; each read off the frame.
package preview

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import raster "libs:libraster/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../image"
import "../listing"

HEAD_BYTES :: 16 * 1024  // of a text file, read for its first lines
TAB_COLUMNS :: 4

Preview :: struct {
    mutex:     sync.Mutex,
    asked:     sync.Cond,  // wanted was set, or closing
    wanted:    Maybe(Request),  // not started; a newer one replaces it
    loaded:    Maybe(Shown),  // the worker's last, until taken
    closing:   bool,
    worker:    ^thread.Thread,  // started at the first request
    // (hole path-fixed) following, Request.path and Shown.path cloned per follow; Paths.
    following: Maybe(string),  // the frame's: the path asked for last
    shown:     Maybe(Shown),  // the frame's
}

Request :: struct {
    path:          string,
    size:          i32,   // pixels an image's thumbnail fits
    large_allowed: bool,  // a model past MODEL_ASK_BYTES is read
}

Shown :: struct {
    path:  string,
    bytes: i64,
    type:  cstring,  // kept by libraster
    body:  Body,
}

Body :: union #no_nil {
    Unshown,
    Unreadable,
    listing.Listing,
    image.Image,
    Model_View,
    Large_Model,
    Text,
}

// Size and type alone: a binary file, a device, a pipe, an image with no thumbnail.
Unshown :: struct {}

Unreadable :: struct {
    problem: os.Error,
}

Text :: struct {
    head: string,  // the first HEAD_BYTES
}

// Asks for path, unless it was the last asked for.
follow :: proc(preview: ^Preview, path: string, size: i32) {
    if following, has := preview.following.?; has && following == path {
        return
    }
    unfollow(preview)
    preview.following = strings.clone(path)
    sync.guard(&preview.mutex)
    if preview.worker == nil {
        preview.worker = thread.create_and_start_with_poly_data(preview, work)
    }
    preview.wanted = Request{strings.clone(path), size, false}
    sync.cond_signal(&preview.asked)
}

// Asks again for the path followed, a large model read this time.
follow_large :: proc(preview: ^Preview, size: i32) {
    following, has := preview.following.?
    if !has {
        return
    }
    sync.guard(&preview.mutex)
    if preview.worker == nil {
        preview.worker = thread.create_and_start_with_poly_data(preview, work)
    }
    if wanted, has_wanted := preview.wanted.?; has_wanted {
        delete(wanted.path)
    }
    preview.wanted = Request{strings.clone(following), size, true}
    sync.cond_signal(&preview.asked)
}

// Nothing to show: the panel keeps only its frame.
unfollow :: proc(preview: ^Preview) {
    if following, has := preview.following.?; has {
        delete(following)
    }
    preview.following = nil
    if shown, has := &preview.shown.?; has {
        shown_free(shown)
    }
    preview.shown = nil
    sync.guard(&preview.mutex)
    if wanted, has := preview.wanted.?; has {
        delete(wanted.path)
    }
    preview.wanted = nil
}

// Lands the worker's last, when it is of the path followed; each frame.
take :: proc(preview: ^Preview) {
    sync.mutex_lock(&preview.mutex)
    loaded, has_loaded := preview.loaded.?
    preview.loaded = nil
    sync.mutex_unlock(&preview.mutex)
    if !has_loaded {
        return
    }
    if following, has := preview.following.?; !has || following != loaded.path {
        shown_free(&loaded)
        return
    }
    if shown, has := &preview.shown.?; has {
        shown_free(shown)
    }
    preview.shown = loaded
}

// Waits for the worker to finish the path it is on.
close :: proc(preview: ^Preview) {
    unfollow(preview)
    if preview.worker == nil {
        return
    }
    sync.mutex_lock(&preview.mutex)
    preview.closing = true
    sync.cond_broadcast(&preview.asked)
    sync.mutex_unlock(&preview.mutex)
    thread.join(preview.worker)
    thread.destroy(preview.worker)
    if loaded, has := &preview.loaded.?; has {
        shown_free(loaded)
    }
}

// A rule down its left edge. The name stays while the path is read; what it holds comes after.
draw :: proc(app: ^ui.App, preview: ^Preview, unsaved: []string, rect: mu.Rect) {
    ctx := app.ctx
    palette := ui.palette(app)
    text_color := ctx.style.colors[.TEXT]
    inner := mu.Rect{rect.x + 1, rect.y, max(rect.w - 1, 1), rect.h}
    mu.draw_rect(ctx, rect, ui.color(palette[1]))
    mu.draw_rect(ctx, {inner.x, inner.y, inner.w, 1}, ui.color(palette[2]))
    for row in 0 ..< rect.h {
        mu.draw_text(ctx, nil, "│", {rect.x, rect.y + row}, ui.color(palette[3]))
    }
    following, has_following := preview.following.?
    if !has_following {
        return
    }
    mu.draw_text(ctx, nil, ui.label_cut(filepath.base(following), int(inner.w)), {inner.x, inner.y}, text_color)
    shown, has_shown := &preview.shown.?
    if !has_shown || shown.path != following || inner.h < 3 {
        return
    }
    body_draw(app, preview, shown, unsaved, {inner.x, inner.y + 1, inner.w, inner.h - 2})
    mu.draw_text(ctx, nil, ui.label_cut(footer(shown), int(inner.w)), {inner.x, inner.y + inner.h - 1}, text_color)
}

@(private = "file")
body_draw :: proc(app: ^ui.App, preview: ^Preview, shown: ^Shown, unsaved: []string, rect: mu.Rect) {
    ctx := app.ctx
    switch &body in shown.body {
    case Unshown:
    case Unreadable:
        mu.draw_text(ctx, nil, ui.label_cut(os.error_string(body.problem), int(rect.w)), {rect.x, rect.y}, ctx.style.colors[.TEXT])
    case listing.Listing:
        listing.draw_still(app, &body, unsaved, rect)
    case image.Image:
        mu.layout_set_next(ctx, rect, false)
        mu.layout_begin_column(ctx)
        image.draw(app, &body)
        mu.layout_end_column(ctx)
    case Model_View:
        model_view_draw(app, &body, rect)
    case Large_Model:
        mu.draw_text(ctx, nil, ui.label_cut("a 3D model past 100 MB", int(rect.w)), {rect.x, rect.y}, ctx.style.colors[.TEXT])
        mu.layout_set_next(ctx, {rect.x, rect.y + 2, min(rect.w, 12), 1}, false)
        mu.layout_begin_column(ctx)
        mu.layout_row(ctx, {-1}, 1)
        if .SUBMIT in ui.text_button(app, "read it") {
            follow_large(preview, i32(max(rect.w * i32(app.screen.cell_width), rect.h * i32(app.screen.cell_height))))
        }
        mu.layout_end_column(ctx)
    case Text:
        text_draw(ctx, body, rect)
    }
}

@(private = "file")
text_draw :: proc(ctx: ^mu.Context, text: Text, rect: mu.Rect) {
    mu.push_clip_rect(ctx, rect)
    defer mu.pop_clip_rect(ctx)
    rest := text.head
    for row in 0 ..< rect.h {
        line := strings.split_lines_iterator(&rest) or_break
        expanded := strings.expand_tabs(line, TAB_COLUMNS, context.temp_allocator)
        mu.draw_text(ctx, nil, expanded, {rect.x, rect.y + row}, ctx.style.colors[.TEXT])
    }
}

// A folder's counts, else the size and type. Temp-allocated.
@(private = "file")
footer :: proc(shown: ^Shown) -> string {
    #partial switch &body in shown.body {
    case listing.Listing:
        return listing.status(&body)
    case Unreadable:
        return string(shown.type)
    case Model_View:
        return fmt.tprintf("%s  %s  %s", bytes_text(shown.bytes), shown.type, model_view_status(&body))
    }
    return fmt.tprintf("%s  %s", bytes_text(shown.bytes), shown.type)
}

@(private = "file")
bytes_text :: proc(count: i64) -> string {
    UNITS :: [?]string{"B", "KB", "MB", "GB", "TB"}
    units := UNITS
    value, unit := f64(count), 0
    for value >= 1000 && unit < len(units) - 1 {
        value /= 1000
        unit += 1
    }
    if unit == 0 {
        return fmt.tprintf("%d B", count)
    }
    return fmt.tprintf("%.1f %s", value, units[unit])
}

@(private = "file")
work :: proc(preview: ^Preview) {
    for {
        sync.mutex_lock(&preview.mutex)
        for preview.wanted == nil && !preview.closing {
            sync.cond_wait(&preview.asked, &preview.mutex)
        }
        if preview.closing {
            sync.mutex_unlock(&preview.mutex)
            return
        }
        request := preview.wanted.?
        preview.wanted = nil
        sync.mutex_unlock(&preview.mutex)

        loaded := load(request)
        free_all(context.temp_allocator)
        sync.mutex_lock(&preview.mutex)
        if stale, has := &preview.loaded.?; has {
            shown_free(stale)
        }
        preview.loaded = loaded
        sync.mutex_unlock(&preview.mutex)
        ui.wake()
    }
}

// Takes request's path. Not os.stat, which opens the file and waits forever on a pipe.
@(private = "file")
load :: proc(request: Request) -> Shown {
    shown := Shown{path = request.path, type = raster.type_of_name(strings.clone_to_cstring(filepath.base(request.path), context.temp_allocator))}
    path := strings.clone_to_cstring(request.path, context.temp_allocator)
    status: linux.Stat
    if problem := linux.stat(path, &status); problem != .NONE {
        shown.body = Unreadable{problem}
        return shown
    }
    shown.bytes = i64(status.size)
    switch {
    case linux.S_ISDIR(status.mode):
        shown.type = "inode/directory"
        folder: listing.Listing
        listing.open(&folder, request.path)
        shown.body = folder
    case !linux.S_ISREG(status.mode):
    case raster.model_named(path):
        if i64(status.size) > MODEL_ASK_BYTES && !request.large_allowed {
            shown.body = Large_Model{}
        } else if model, opened := model_view_open(request.path); opened {
            shown.body = model
        } else {
            shown.body = head_read(path)
        }
    case strings.has_prefix(string(shown.type), "image/"):
        picture: image.Image
        if image.open_thumbnail(&picture, request.path, request.size) {
            shown.body = picture
        }
    case:
        shown.body = head_read(path)
    }
    return shown
}

// Text, or Unshown when the head has a 0 byte, which text has none of. Nonblocking, in case the
// file became a pipe since its stat.
@(private = "file")
head_read :: proc(path: cstring) -> Body {
    file, problem := linux.open(path, {.NONBLOCK, .CLOEXEC})
    if problem != .NONE {
        return Unreadable{problem}
    }
    defer linux.close(file)
    head := make([]u8, HEAD_BYTES, context.temp_allocator)
    length := 0
    for length < len(head) {
        count, read_problem := linux.read(file, head[length:])
        if read_problem != .NONE {
            return Unreadable{read_problem}
        }
        if count == 0 {
            break
        }
        length += count
    }
    if slice.contains(head[:length], 0) {
        return Unshown{}
    }
    return Text{strings.clone(string(head[:length]))}
}

@(private = "file")
shown_free :: proc(shown: ^Shown) {
    delete(shown.path)
    switch &body in shown.body {
    case Unshown, Unreadable:
    case listing.Listing:
        listing.close(&body)
    case image.Image:
        image.close(&body)
    case Model_View:
        model_view_close(&body)
    case Large_Model:
    case Text:
        delete(body.head)
    }
}
