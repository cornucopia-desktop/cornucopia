package figer

import "core:math"
import ui "figlibs:libsc2ui/src"
import mu "../../vendor/microui"

ARRANGEMENT_FILL :: 2.0 / 3  // of the rect, the most the boxes fill; the rest is room to drag into

// Boxes the user drags with the mouse, each a rect in the home's units, drawn to fit the rows.
// A drop meets the edges of the others in reach, and is a Change.
Arrangement :: struct {
    boxes: [dynamic]Arranged_Box,
    drag:  Maybe(Arrangement_Drag),
}

Arranged_Box :: struct {
    label:    string,
    position: [2]i32,
    size:     [2]i32,
}

// The view is held from the drag's start, so the box moves with the mouse.
Arrangement_Drag :: struct {
    box:     int,
    grabbed: mu.Vec2,  // the mouse's cell then
    start:   [2]i32,   // the box's position then
    view:    Arrangement_View,
}

// The units at the rect's top-left cell, and the units one cell spans across and down.
Arrangement_View :: struct {
    origin: [2]f64,
    cell:   [2]f64,
}

// Draws the boxes, each in its own accent, the dragged one on top; a press on one drags it.
arrangement_draw :: proc(figer: ^Figer, name: string, arrangement: ^Arrangement, events: ^[dynamic]Event) {
    ctx := figer.ctx
    rect := mu.layout_next(ctx)
    view := arrangement_view(figer, arrangement.boxes[:], rect)
    order := make([dynamic]int, context.temp_allocator)
    for index in 0 ..< len(arrangement.boxes) {
        append(&order, index)
    }
    if drag, dragging := arrangement.drag.?; dragging {
        view = drag.view
        box := &arrangement.boxes[drag.box]
        if mu.mouse_over(ctx, rect) {
            moved := ctx.mouse_pos - drag.grabbed
            box.position = drag.start + {i32(math.round(f64(moved.x) * view.cell.x)), i32(math.round(f64(moved.y) * view.cell.y))}
        }
        if .LEFT not_in ctx.mouse_down_bits {
            arrangement_snap(arrangement.boxes[:], drag.box, max(view.cell.x, view.cell.y))
            arrangement.drag = nil
            if box.position != drag.start {
                append(events, Change{name})
            }
        }
        ordered_remove(&order, drag.box)
        append(&order, drag.box)
    } else if .LEFT in ctx.mouse_pressed_bits {
        #reverse for index in order {
            if mu.mouse_over(ctx, arrangement_rect(view, arrangement.boxes[index], rect)) {
                arrangement.drag = Arrangement_Drag{index, ctx.mouse_pos, arrangement.boxes[index].position, view}
                break
            }
        }
    }
    ink := ui.palette(figer)[0]
    for index in order {
        box := arrangement.boxes[index]
        shown := arrangement_rect(view, box, rect)
        ui.button_draw(figer, shown, ui.accent(figer, index, len(arrangement.boxes) - 1), ink)
        label := ui.label_cut(box.label, int(shown.w))
        mu.draw_text(ctx, nil, label, {shown.x + (shown.w - ctx.text_width(nil, label)) / 2, shown.y + (shown.h - 1) / 2}, ui.color(ink))
    }
}

// Fits every box in ARRANGEMENT_FILL of rect, centred, true to its shape in pixels.
@(private = "file")
arrangement_view :: proc(figer: ^Figer, boxes: []Arranged_Box, rect: mu.Rect) -> Arrangement_View {
    if len(boxes) == 0 {
        return {cell = {1, 1}}
    }
    low, high := [2]f64{math.F64_MAX, math.F64_MAX}, [2]f64{-math.F64_MAX, -math.F64_MAX}
    for box in boxes {
        low = {min(low.x, f64(box.position.x)), min(low.y, f64(box.position.y))}
        high = {max(high.x, f64(box.position.x + box.size.x)), max(high.y, f64(box.position.y + box.size.y))}
    }
    pixel := [2]f64{f64(max(figer.screen.cell_width, 1)), f64(max(figer.screen.cell_height, 1))}
    cells := [2]f64{f64(rect.w), f64(rect.h)}
    span := (high - low) / (cells * pixel * ARRANGEMENT_FILL)
    cell := max(span.x, span.y, 1) * pixel
    return {origin = (low + high - cells * cell) / 2, cell = cell}
}

// The cells box takes in rect; at least one, so a small box still shows.
@(private = "file")
arrangement_rect :: proc(view: Arrangement_View, box: Arranged_Box, rect: mu.Rect) -> mu.Rect {
    cell :: proc(view: Arrangement_View, units: [2]i32) -> [2]i32 {
        shown := ([2]f64{f64(units.x), f64(units.y)} - view.origin) / view.cell
        return {i32(math.round(shown.x)), i32(math.round(shown.y))}
    }
    top_left, bottom_right := cell(view, box.position), cell(view, box.position + box.size)
    return {rect.x + top_left.x, rect.y + top_left.y, max(bottom_right.x - top_left.x, 1), max(bottom_right.y - top_left.y, 1)}
}

// Moves the box at moved, on each axis, so its nearest edge within reach meets an edge of another.
@(private = "file")
arrangement_snap :: proc(boxes: []Arranged_Box, moved: int, reach: f64) {
    box := &boxes[moved]
    for axis in 0 ..< 2 {
        nearest, shift := reach, i32(0)
        for other, index in boxes {
            if index == moved {
                continue
            }
            low, high := other.position[axis], other.position[axis] + other.size[axis]
            for wanted in ([4]i32{low, high, low - box.size[axis], high - box.size[axis]}) {
                if distance := abs(f64(wanted - box.position[axis])); distance < nearest {
                    nearest, shift = distance, wanted - box.position[axis]
                }
            }
        }
        box.position[axis] += shift
    }
}
