package ui

import "core:fmt"
import "core:slice"
import "core:strings"
import raster "libs:libraster/src"
import mu "../../../vendor/microui"
import "sc2"

DRAG_ICON_ROWS :: 4  // cells tall

// Files dragged through sc2, whose contract.md says how: each frame a widget may offer the paths
// a left drag from the held press carries, and say what a drop over the window does. Neither
// said this frame means no drag, and drops refused.
Drag :: struct {
    offered:        bool,
    preference:     Drop_Action,
    paste_sequence: u32,  // the newest paste or drop looked at
}

Drop_Action :: enum u8 {
    None = sc2.ACTION_NONE,
    Copy = sc2.ACTION_COPY,
    Move = sc2.ACTION_MOVE,
}

// Paths dropped on the window, temp-allocated, and the cell they fell on.
Drop :: struct {
    paths:  []string,
    place:  mu.Vec2,
    action: Drop_Action,  // the compositor's, from the preference and its keys
}

// A left drag from the press held now carries paths, each absolute, and shows their icons
// stacked with their count by the pointer. false, and none, when there are none or they do not fit.
drag_paths_offer :: proc(app: ^App, paths: []string) -> bool {
    screen := app.screen
    length := 0
    for path in paths {
        if length + len(path) + 1 > sc2.DRAG_CAPACITY {
            return false
        }
        length += copy(screen.drag[length:], path)
        screen.drag[length] = 0
        length += 1
    }
    if length == 0 {
        return false
    }
    screen.drag_length = u32(length)
    state := container_of(app.ctx, State, "ctx")
    state.drag.offered = true
    drag_icon_show(state, paths)
    return true
}

// Painted once per size and set of shown paths, then kept with the pictures.
@(private = "file")
drag_icon_show :: proc(state: ^State, paths: []string) {
    screen := state.app.screen
    screen.drag_icon_shown = 0
    size := min(int(screen.cell_height) * DRAG_ICON_ROWS, sc2.DRAG_ICON_CAPACITY, raster.STACK_SIZE_MAXIMUM)
    if size < raster.STACK_SIZE_MINIMUM {
        return
    }
    shown := paths[:min(len(paths), raster.STACK_SHOWN)]
    key := fmt.tprintf("drag %d %d %s", size, len(paths), strings.join(shown, "\x00", context.temp_allocator))
    image, found := picture_find(state.app, key)
    if !found {
        if image, found = drag_icon_paint(state, shown, len(paths), size, key); !found {
            return
        }
    }
    screen.drag_icon_offset = u32(image.offset)
    screen.drag_icon_width, screen.drag_icon_height = u16(image.width), u16(image.height)
    screen.drag_icon_left = i16(screen.cell_height / 2)  // below and right of the pointer
    screen.drag_icon_top = screen.drag_icon_left
    screen.drag_icon_shown = 1
}

// Each shown path's thumbnail once found, else its type's icon.
@(private = "file")
drag_icon_paint :: proc(state: ^State, shown: []string, count, size: int, key: string) -> (image: Image, ok: bool) {
    sources := make([dynamic]raster.Image, context.temp_allocator)
    defer for &source in sources {
        raster.free(&source)
    }
    screen := state.app.screen
    row_size := icon_size(screen, {0, 0, ICON_COLUMNS, 1})
    tile_size := icon_size(screen, tile_icon_rect(screen, {0, 0, TILE_COLUMNS, TILE_ROWS}))
    for path in shown {
        icon := path_icon(state, path, row_size)
        tile, tile_known := state.images.paths[path_source(tile_size, path)]  // a grid's, not asked here
        thumbnailed := icon.thumbnail == .Found || tile_known && tile.thumbnail == .Found
        found: raster.Image
        name := strings.clone_to_cstring(path, context.temp_allocator)
        if thumbnailed && raster.thumbnail(name, i32(size), &found) || raster.icon_by_type(icon.type, i32(size), &found) {
            append(&sources, found)
        }
    }
    if len(sources) == 0 {
        return
    }
    colors := palette(state.app)
    stack: raster.Image
    raster.stack(raw_data(sources), i32(len(sources)), i64(count), pixel(colors[0xD]), pixel(colors[0]), i32(size), &stack) or_return
    defer raster.free(&stack)
    pixels: []u8
    image, pixels = picture_store(state.app, key, int(stack.width), int(stack.height)) or_return
    copy(pixels, slice.to_bytes(stack.pixels[:stack.width * stack.height]))
    return image, true
}

// What a drop over the window does this frame.
drop_preference_set :: proc(app: ^App, action: Drop_Action) {
    container_of(app.ctx, State, "ctx").drag.preference = action
}

// After each frame: what it offered and preferred, tied to the press held now.
drag_publish :: proc(state: ^State) {
    screen, drag := state.app.screen, &state.drag
    screen.drag_kind = drag.offered ? sc2.DRAG_PATHS : sc2.DRAG_NONE
    screen.drag_press = screen.mouse_transitions[sc2.MOUSE_LEFT]
    screen.drop_preference = u8(drag.preference)
    if !drag.offered {
        screen.drag_icon_shown = 0
    }
    drag.offered, drag.preference = false, .None
}

// The cell a drag over the window is on, any program's.
drag_over :: proc(app: ^App) -> (place: mu.Vec2, over: bool) {
    screen := app.screen
    if screen.dragged_over == 0 {
        return
    }
    return cell_at(&container_of(app.ctx, State, "ctx").picture, screen.drag_column, screen.drag_row), true
}

// From our drag's start, which lets the left button go, to its end: a release then is no click.
drag_running :: proc(app: ^App) -> bool {
    return app.screen.drag_running != 0
}

// The drop of local files that came since the last look, if one did.
drop_take :: proc(app: ^App) -> (drop: Drop, dropped: bool) {
    state := container_of(app.ctx, State, "ctx")
    screen := app.screen
    if screen.paste_sequence == state.drag.paste_sequence {
        return
    }
    state.drag.paste_sequence = screen.paste_sequence
    if screen.paste_source != sc2.PASTE_DROP || screen.paste_data != sc2.DATA_PATHS {
        return
    }
    paths := make([dynamic]string, context.temp_allocator)
    rest := string(screen.paste[:min(screen.paste_length, sc2.PASTE_CAPACITY)])
    for len(rest) > 0 {
        path, _, after := strings.partition(rest, "\x00")
        if path != "" {
            append(&paths, strings.clone(path, context.temp_allocator))
        }
        rest = after
    }
    place := cell_at(&state.picture, screen.drop_column, screen.drop_row)
    return {paths[:], place, Drop_Action(screen.drop_action)}, len(paths) > 0
}
