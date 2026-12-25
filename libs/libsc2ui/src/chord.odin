package ui

import "core:slice"
import "core:strings"
import mu "../../../vendor/microui"

// A key and the modifiers held with it, as a bind names it: alt+shift+Return.
Chord :: struct {
    modifiers: bit_set[Modifier],
    scancode:  int,
}

Modifier :: enum {
    Alt,
    Ctrl,
    Shift,
}

MODIFIER_NAMES := [Modifier]string {
    .Alt   = "alt",
    .Ctrl  = "ctrl",
    .Shift = "shift",
}

MODIFIER_KEYS := [Modifier]mu.Key {
    .Alt   = .ALT,
    .Ctrl  = .CTRL,
    .Shift = .SHIFT,
}

// oranger's key names, by evdev scancode.
KEY_NAMES := [?]struct {
    name:     string,
    scancode: int,
}{
    {"Escape", 1}, {"1", 2}, {"2", 3}, {"3", 4}, {"4", 5}, {"5", 6}, {"6", 7}, {"7", 8}, {"8", 9},
    {"9", 10}, {"0", 11}, {"minus", 12}, {"equal", 13}, {"BackSpace", 14}, {"Tab", 15},
    {"q", 16}, {"w", 17}, {"e", 18}, {"r", 19}, {"t", 20}, {"y", 21}, {"u", 22}, {"i", 23},
    {"o", 24}, {"p", 25}, {"bracketleft", 26}, {"bracketright", 27}, {"Return", 28},
    {"a", 30}, {"s", 31}, {"d", 32}, {"f", 33}, {"g", 34}, {"h", 35}, {"j", 36}, {"k", 37},
    {"l", 38}, {"semicolon", 39}, {"apostrophe", 40}, {"grave", 41}, {"backslash", 43},
    {"z", 44}, {"x", 45}, {"c", 46}, {"v", 47}, {"b", 48}, {"n", 49}, {"m", 50}, {"comma", 51},
    {"period", 52}, {"slash", 53}, {"space", 57},
    {"F1", 59}, {"F2", 60}, {"F3", 61}, {"F4", 62}, {"F5", 63}, {"F6", 64}, {"F7", 65},
    {"F8", 66}, {"F9", 67}, {"F10", 68}, {"F11", 87}, {"F12", 88},
    {"Home", 102}, {"Up", 103}, {"Prior", 104}, {"Left", 105}, {"Right", 106}, {"End", 107},
    {"Down", 108}, {"Next", 109}, {"Insert", 110}, {"Delete", 111},
}

// Modifiers and one key joined by +.
chord_read :: proc(text: string) -> (chord: Chord, ok: bool) {
    words := strings.split(text, "+", context.temp_allocator)
    modifiers: for word in words[:len(words) - 1] {
        for name, modifier in MODIFIER_NAMES {
            if name == word {
                chord.modifiers += {modifier}
                continue modifiers
            }
        }
        return {}, false
    }
    for entry in KEY_NAMES {
        if entry.name == words[len(words) - 1] {
            chord.scancode = entry.scancode
            return chord, true
        }
    }
    return {}, false
}

// Its key's presses this tick with exactly its modifiers held, repeats included: the arrows and
// pages repeat here, backspace, delete and return as sc2 repeats their text.
chord_presses :: proc(app: ^App, chord: Chord) -> int {
    held: bit_set[Modifier]
    for key, modifier in MODIFIER_KEYS {
        if key in app.ctx.key_down_bits {
            held += {modifier}
        }
    }
    if held != chord.modifiers {
        return 0
    }
    input := &container_of(app.ctx, State, "ctx").input
    presses := input.went_down[chord.scancode] ? 1 : 0
    for navigation in REPEATING {
        if NAVIGATION_SCANCODES[navigation] == chord.scancode {
            presses = max(presses, input.presses[navigation])
        }
    }
    for entry in TEXT_KEYS {
        if entry.scancode == chord.scancode {
            presses = max(presses, slice.count(input.typed[:], entry.codepoint))
        }
    }
    return presses
}

// Whether the key types a character: a letter, digit, mark or space. Return and tab do not.
key_is_character :: proc(scancode: int) -> bool {
    switch scancode {
    case 2 ..= 13, 16 ..= 27, 30 ..= 41, 43 ..= 53, 57:
        return true
    }
    return false
}

// Whether it is one of the ctrl chords microui's textbox takes.
chord_edits_field :: proc(chord: Chord) -> bool {
    if chord.modifiers - {.Shift} != {.Ctrl} {
        return false
    }
    switch chord.scancode {
    case 30, 45, 46, 47:  // a, x, c, v
        return true
    case 14, 102, 105, 106, 107, 111:  // BackSpace, Home, Left, Right, End, Delete
        return true
    }
    return false
}

// Takes this tick's key presses and text, so no widget after sees them.
input_take :: proc(app: ^App) {
    input := &container_of(app.ctx, State, "ctx").input
    input.went_down = {}
    input.presses = {}
    clear(&input.typed)
    app.ctx.key_pressed_bits = {}
    strings.builder_reset(&app.ctx.text_input)
}
