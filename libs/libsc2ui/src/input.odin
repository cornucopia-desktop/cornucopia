package ui

import "core:slice"
import "core:time"
import "core:unicode/utf8"
import mu "../../../vendor/microui"
import "sc2"

// What was seen at the last tick, so each tick passes on only what changed.
Input :: struct {
    key_transitions:   [512]u8,
    went_down:         [512]bool,  // this tick's, by scancode
    mouse_transitions: [3]u8,
    text_read_index:   u32,
    wheel_total:       i32,
    navigation:        [Navigation]u8,  // their own transitions: home and end are microui's too
    presses:           [Navigation]int, // this tick's, repeats included
    held_since:        [Navigation]time.Tick,
    repeated:          [Navigation]int,
    // (hole typed-fixed :tags (memory ui) :sev polish) typed is a [dynamic]rune refilled each tick from sc2's text ring; [sc2.TEXT_CAPACITY]rune and a count hold any tick's.
    typed:             [dynamic]rune,  // this tick's text as the host sent it, control codes too
    mouse_moved:       bool,  // this tick, to another cell or by the wheel
}

// The keys a list or a row of buttons moves by. sc2 repeats only keys that type text, so the arrows
// and pages repeat here, at cornucopia's input defaults.
Navigation :: enum {
    UP,
    DOWN,
    LEFT,
    RIGHT,
    PAGE_UP,
    PAGE_DOWN,
    HOME,
    END,
    ENTER,
    SPACE,
    ESCAPE,
    TAB,
}

NAVIGATION_SCANCODES := [Navigation]int {
    .UP        = 103,
    .DOWN      = 108,
    .LEFT      = 105,
    .RIGHT     = 106,
    .PAGE_UP   = 104,
    .PAGE_DOWN = 109,
    .HOME      = 102,
    .END       = 107,
    .ENTER     = 28,
    .SPACE     = 57,
    .ESCAPE    = 1,
    .TAB       = 15,
}

REPEATING :: bit_set[Navigation]{.UP, .DOWN, .LEFT, .RIGHT, .PAGE_UP, .PAGE_DOWN}
REPEAT_DELAY :: 250 * time.Millisecond
REPEAT_RATE :: 40  // a second
HELD_TICK_RATE :: 120  // ticks a second while a key repeats, since an idle program sleeps

DIGIT_SCANCODE :: 2  // evdev's 1; 2 to 9 follow it
CTRL_SCANCODES :: [2]int{29, 97}
MODIFIER_SCANCODES :: [8]int{42, 54, 29, 97, 56, 100, 125, 126}  // shift, ctrl, alt, super; both sides

// Evdev scancodes; either side of a modifier counts. Backspace, return and delete come through
// text instead, since only text repeats while a key is held.
KEY_SCANCODES := [?]struct {
    scancode: int,
    key:      mu.Key,
}{
    {42, .SHIFT}, {54, .SHIFT}, {29, .CTRL}, {97, .CTRL}, {56, .ALT}, {100, .ALT},
    {105, .LEFT}, {106, .RIGHT}, {102, .HOME}, {107, .END},
    {30, .A}, {45, .X}, {46, .C}, {47, .V},
}

// Navigation keys a textbox moves its cursor by, which repeat while held as navigation does.
TEXTBOX_REPEATS := [?]struct {
    navigation: Navigation,
    key:        mu.Key,
}{{.LEFT, .LEFT}, {.RIGHT, .RIGHT}}

TEXT_KEYS := [?]struct {
    codepoint: rune,
    key:       mu.Key,
    scancode:  int,
}{{0x08, .BACKSPACE, 14}, {0x0d, .RETURN, 28}, {0x7f, .DELETE, 111}}

MOUSE_BUTTONS := [3]mu.Mouse{sc2.MOUSE_LEFT = .LEFT, sc2.MOUSE_RIGHT = .RIGHT, sc2.MOUSE_MIDDLE = .MIDDLE}

// The mouse goes in as the cell drawn under it: a layer scrolled by eighths shows its cells that
// much higher and further left, and so do the layers inside it.
// The cell at a place in eighths, as the layer drawn there scrolls it.
cell_at :: proc(picture: ^Picture, column, row: i16) -> mu.Vec2 {
    eighths := mu.Vec2{i32(column), i32(row)}
    cell := eighths / 8
    for layer in picture.layers {
        if cell.x >= layer.shown.x && cell.x < layer.shown.x + layer.shown.w &&
           cell.y >= layer.shown.y && cell.y < layer.shown.y + layer.shown.h {
            eighths += layer.eighths
        }
    }
    return {eighths.x >> 3, eighths.y >> 3}
}

input_feed :: proc(input: ^Input, ctx: ^mu.Context, screen: ^sc2.Screen, picture: ^Picture) {
    column, row := i32(-1), i32(-1)
    input.mouse_moved = false
    if screen.mouse_node != sc2.MOUSE_OUTSIDE {
        cell := cell_at(picture, screen.mouse_column, screen.mouse_row)
        column, row = cell.x, cell.y
        input.mouse_moved = column != ctx.mouse_pos.x || row != ctx.mouse_pos.y || screen.wheel_total != input.wheel_total
    }
    mu.input_mouse_move(ctx, column, row)
    for &seen, scancode in input.key_transitions {
        input.went_down[scancode], _ = transitions(&seen, screen.key_transitions[scancode])
    }
    for key in mu.Key {
        pressed, held := false, false
        for entry in KEY_SCANCODES {
            if entry.key == key {
                pressed |= input.went_down[entry.scancode]
                held |= screen.key_transitions[entry.scancode] % 2 == 1
            }
        }
        if pressed {
            mu.input_key_down(ctx, key)
        }
        if !held {
            mu.input_key_up(ctx, key)
        }
    }
    // microui counts a release as a click, so only a real release goes in, in the order it happened.
    for button, index in MOUSE_BUTTONS {
        now := screen.mouse_transitions[index]
        pressed, released := transitions(&input.mouse_transitions[index], now)
        held := now % 2 == 1
        if released && held {
            mu.input_mouse_up(ctx, column, row, button)
        }
        if pressed {
            mu.input_mouse_down(ctx, column, row, button)
        }
        if released && !held {
            mu.input_mouse_up(ctx, column, row, button)
        }
    }
    mu.input_scroll(ctx, 0, screen.wheel_total - input.wheel_total)  // eighths, microui's scroll steps
    navigation_feed(input, screen)
    for entry in TEXTBOX_REPEATS {
        if input.presses[entry.navigation] > 0 {
            mu.input_key_down(ctx, entry.key)
        }
    }
    input.wheel_total = screen.wheel_total
    clear(&input.typed)
    for ; input.text_read_index != screen.text_write_index; input.text_read_index += 1 {
        codepoint := rune(screen.text[input.text_read_index % sc2.TEXT_CAPACITY])
        append(&input.typed, codepoint)
        text_key(ctx, codepoint)
    }
}

// Whether the key or button went down, and went up, since the last tick; both for a quick click.
transitions :: proc(seen: ^u8, now: u8) -> (pressed, released: bool) {
    changes := now - seen^
    seen^ = now
    held := now % 2 == 1
    return changes >= 2 || (changes == 1 && held), changes >= 2 || (changes == 1 && !held)
}

text_key :: proc(ctx: ^mu.Context, codepoint: rune) {
    for entry in TEXT_KEYS {
        if entry.codepoint == codepoint {
            mu.input_key_down(ctx, entry.key)
            mu.input_key_up(ctx, entry.key)
            return
        }
    }
    if codepoint >= ' ' {
        bytes, length := utf8.encode_rune(codepoint)
        mu.input_text(ctx, string(bytes[:length]))
    }
}

// This tick's navigation presses, repeats included, for an app's own keys.
navigation_presses :: proc(app: ^App) -> [Navigation]int {
    return container_of(app.ctx, State, "ctx").input.presses
}

// Whether the mouse went to another cell, or the wheel turned, this tick.
mouse_moved :: proc(app: ^App) -> bool {
    return container_of(app.ctx, State, "ctx").input.mouse_moved
}

// This tick's text as the host sent it, with ctrl's control codes, return, escape and the rest
// that microui's text leaves out: what a terminal needs.
text_typed :: proc(app: ^App) -> []rune {
    return container_of(app.ctx, State, "ctx").input.typed[:]
}

// The digit 1 to 9 pressed with ctrl held this tick, by its key: ctrl turns most digits' text
// into control codes.
ctrl_digit :: proc(app: ^App) -> (digit: int, pressed: bool) {
    if .CTRL not_in app.ctx.key_down_bits {
        return
    }
    for candidate in 1 ..= 9 {
        if key_went_down(app, DIGIT_SCANCODE + candidate - 1) {
            return candidate, true
        }
    }
    return
}

// Whether the key with this evdev scancode went down this tick.
key_went_down :: proc(app: ^App, scancode: int) -> bool {
    return container_of(app.ctx, State, "ctx").input.went_down[scancode]
}

// Whether a key other than ctrl went down this tick.
non_ctrl_key_pressed :: proc(app: ^App) -> bool {
    for went_down, scancode in container_of(app.ctx, State, "ctx").input.went_down {
        if went_down && scancode != CTRL_SCANCODES[0] && scancode != CTRL_SCANCODES[1] {
            return true
        }
    }
    return false
}

// Whether a key other than shift, ctrl, alt or super went down this tick.
non_modifier_key_pressed :: proc(app: ^App) -> bool {
    modifiers := MODIFIER_SCANCODES
    for went_down, scancode in container_of(app.ctx, State, "ctx").input.went_down {
        if went_down && !slice.contains(modifiers[:], scancode) {
            return true
        }
    }
    return false
}

// The control code each of these keys types.
@(private = "file")
NAVIGATION_CODES := [?]struct {
    navigation: Navigation,
    codepoint:  rune,
    key:        Maybe(mu.Key),  // microui's, for those it has
}{{.ENTER, 0x0d, mu.Key.RETURN}, {.TAB, 0x09, nil}, {.ESCAPE, 0x1b, nil}}

// Takes this tick's presses of key, so nothing after sees them: no widget, a textbox included,
// and no chord.
navigation_take :: proc(app: ^App, key: Navigation) {
    input := &container_of(app.ctx, State, "ctx").input
    input.presses[key] = 0
    input.went_down[NAVIGATION_SCANCODES[key]] = false
    for entry in TEXTBOX_REPEATS {
        if entry.navigation == key {
            app.ctx.key_pressed_bits -= {entry.key}
        }
    }
    for entry in NAVIGATION_CODES {
        if entry.navigation != key {
            continue
        }
        kept := 0
        for each in input.typed {
            if each != entry.codepoint {
                input.typed[kept] = each
                kept += 1
            }
        }
        resize(&input.typed, kept)
        if microui_key, has := entry.key.?; has {
            app.ctx.key_pressed_bits -= {microui_key}
        }
    }
}

navigation_feed :: proc(input: ^Input, screen: ^sc2.Screen) {
    now := time.tick_now()
    repeating := false
    for key in Navigation {
        transitions_now := screen.key_transitions[NAVIGATION_SCANCODES[key]]
        pressed, _ := transitions(&input.navigation[key], transitions_now)
        input.presses[key] = pressed ? 1 : 0
        if pressed {
            input.held_since[key], input.repeated[key] = now, 0
        }
        if transitions_now % 2 == 1 && key in REPEATING {
            repeating = true
            elapsed := time.tick_diff(input.held_since[key], now)
            if elapsed > REPEAT_DELAY {
                due := 1 + int((elapsed - REPEAT_DELAY) * REPEAT_RATE / time.Second)
                input.presses[key] += due - input.repeated[key]
                input.repeated[key] = due
            }
        }
    }
    // (hole key-repeat-timing :tags ui :sev gap :needs sc2-tick-split) held-key repeat leans on sc2_tick waking at idle_tick_rate; an outside loop is never told when to tick again.
    screen.idle_tick_rate = repeating ? HELD_TICK_RATE : 0
}
