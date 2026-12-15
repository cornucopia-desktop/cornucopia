// A 3D model in the preview, turned by a drag. Its frames are drawn off the UI thread: a moving one
// at once, then the still, a chunk at a time, given up for a newer view.
package preview

import "core:fmt"
import "core:math"
import "core:math/bits"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import raster "libs:libraster/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

MODEL_ASK_BYTES :: 100 * 1000 * 1000  // past it, the panel asks before it reads a model
ORBIT_PER_PIXEL :: 0.0085             // radians a pixel dragged, as flea turns
PITCH_LIMIT :: 89 * math.PI / 180     // short of straight up or down, so the model never flips
STILL_CHUNK :: 20_000                 // triangles of a still between looks for a newer view

Model_View :: struct {
    model:              ^raster.Model,  // nothing changes it once open, so the painter reads it too
    // (hole path-fixed) path cloned per view; a Path.
    path:               string,
    azimuth, elevation: f32,
    dragged_from:       Maybe([2]i32),  // the mouse, in eighths of a cell, while a drag turns it
    asked:              Paint,
    shown:              u64,            // the painter's frame count last stored
    painter:            ^Painter,       // started at the first draw
}

// A model too large to read without asking.
Large_Model :: struct {}

Paint :: struct {
    view:          raster.View,
    ink:           u32,
    width, height: i32,
}

Painter :: struct {
    mutex:       sync.Mutex,
    asked:       sync.Cond,  // wanted was set, or closing
    wanted:      Maybe(Paint),
    closing:     bool,
    model:       ^raster.Model,
    frame:       []u32,  // the newest finished, at frame_paint's size
    frame_paint: Paint,
    count:       u64,    // frames finished
    thread:      ^thread.Thread,
}

model_view_open :: proc(path: string) -> (view: Model_View, ok: bool) {
    view.model = raster.model_open(strings.clone_to_cstring(path, context.temp_allocator))
    if view.model == nil {
        return
    }
    home := raster.model_home(view.model, 1, 1)
    view.path = strings.clone(path)
    view.azimuth, view.elevation = home.azimuth, home.elevation
    return view, true
}

model_view_close :: proc(view: ^Model_View) {
    if view.painter != nil {
        sync.mutex_lock(&view.painter.mutex)
        view.painter.closing = true
        sync.cond_broadcast(&view.painter.asked)
        sync.mutex_unlock(&view.painter.mutex)
        thread.join(view.painter.thread)
        thread.destroy(view.painter.thread)
        delete(view.painter.frame)
        free(view.painter)
    }
    raster.model_close(view.model)
    delete(view.path)
}

// Its triangle count, for the footer. Temp-allocated.
model_view_status :: proc(view: ^Model_View) -> string {
    return fmt.tprintf("%d triangles", raster.model_triangle_count(view.model))
}

model_view_draw :: proc(app: ^ui.App, view: ^Model_View, rect: mu.Rect) {
    ctx := app.ctx
    cell_width, cell_height := i32(app.screen.cell_width), i32(app.screen.cell_height)
    if cell_width == 0 || rect.w <= 0 || rect.h <= 0 {
        return
    }
    id := mu.get_id(ctx, uintptr(view))
    mu.update_control(ctx, id, rect, {.HOLD_FOCUS})
    mouse := [2]i32{i32(app.screen.mouse_column), i32(app.screen.mouse_row)}
    if ctx.focus_id == id && .LEFT in ctx.mouse_down_bits {
        if from, dragging := view.dragged_from.?; dragging {
            view.azimuth -= f32((mouse.x - from.x) * cell_width) / 8 * ORBIT_PER_PIXEL
            view.elevation = clamp(view.elevation + f32((mouse.y - from.y) * cell_height) / 8 * ORBIT_PER_PIXEL, -PITCH_LIMIT, PITCH_LIMIT)
        }
        view.dragged_from = mouse
    } else {
        view.dragged_from = nil
    }

    width, height := min(rect.w * cell_width, raster.MODEL_SIDE_MAXIMUM), min(rect.h * cell_height, raster.MODEL_SIDE_MAXIMUM)
    turned := raster.model_home(view.model, width, height)
    turned.azimuth, turned.elevation = view.azimuth, view.elevation
    paint := Paint{turned, bits.byte_swap(ui.palette(app)[5]), width, height}  // base05, the text, as R, G, B, A bytes
    if paint != view.asked {
        painter_ask(view, paint)
        view.asked = paint
    }

    key := fmt.tprintf("model %s", view.path)
    painter := view.painter
    sync.mutex_lock(&painter.mutex)
    image, stored := ui.picture_last_frame(app, key, int(painter.frame_paint.width), int(painter.frame_paint.height))
    if (painter.count != view.shown || !stored) && len(painter.frame) > 0 {
        pixels: []u8
        if image, pixels, stored = ui.picture_next_frame(app, key, int(painter.frame_paint.width), int(painter.frame_paint.height)); stored {
            copy(pixels, slice.to_bytes(painter.frame))
            view.shown = painter.count
        }
    }
    sync.mutex_unlock(&painter.mutex)
    if stored {
        ui.picture_draw(app, rect, image)
    }
}

@(private = "file")
painter_ask :: proc(view: ^Model_View, paint: Paint) {
    if view.painter == nil {
        view.painter = new(Painter)
        view.painter.model = view.model
        view.painter.thread = thread.create_and_start_with_poly_data(view.painter, paint_work)
    }
    sync.guard(&view.painter.mutex)
    view.painter.wanted = paint
    sync.cond_signal(&view.painter.asked)
}

@(private = "file")
paint_work :: proc(painter: ^Painter) {
    pixels: [dynamic]u32
    defer delete(pixels)
    for {
        sync.mutex_lock(&painter.mutex)
        for painter.wanted == nil && !painter.closing {
            sync.cond_wait(&painter.asked, &painter.mutex)
        }
        if painter.closing {
            sync.mutex_unlock(&painter.mutex)
            return
        }
        paint := painter.wanted.?
        painter.wanted = nil
        sync.mutex_unlock(&painter.mutex)

        resize(&pixels, int(paint.width * paint.height))
        if raster.model_draw_moving(painter.model, paint.view, paint.ink, paint.width, paint.height, raw_data(pixels)) {
            frame_finish(painter, paint, pixels[:])
        }
        still := raster.still_begin(painter.model, paint.view, paint.ink, paint.width, paint.height)
        done := still == nil
        for !done && !newer(painter) {
            done = raster.still_step(still, STILL_CHUNK)
        }
        if done && still != nil && raster.still_resolve(still, raw_data(pixels)) {
            frame_finish(painter, paint, pixels[:])
        }
        raster.still_end(still)
    }
}

@(private = "file")
newer :: proc(painter: ^Painter) -> bool {
    sync.guard(&painter.mutex)
    return painter.wanted != nil || painter.closing
}

@(private = "file")
frame_finish :: proc(painter: ^Painter, paint: Paint, pixels: []u32) {
    sync.mutex_lock(&painter.mutex)
    delete(painter.frame)
    painter.frame = make([]u32, len(pixels))
    copy(painter.frame, pixels)
    painter.frame_paint = paint
    painter.count += 1
    sync.mutex_unlock(&painter.mutex)
    ui.wake()
}
