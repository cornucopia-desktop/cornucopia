package ui

import "core:strings"
import mu "../../../vendor/microui"
import "sc2"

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

// A left drag from the press held now carries paths, each absolute. false, and none, when there
// are none or they do not fit.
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
    container_of(app.ctx, State, "ctx").drag.offered = true
    return true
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
