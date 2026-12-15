// Who takes the keys, popups aside: link mode, else the command line while it is typed in, else
// the shown view. Each is read from the state that already says so.
package pome

import ui "libs:libsc2ui/src"
import "pear:host"
import "links"

Keys :: enum {
    View,
    Command_Line,
    Links,
}

ARROWS := [links.Direction]ui.Navigation {
    .Left  = .LEFT,
    .Right = .RIGHT,
    .Up    = .UP,
    .Down  = .DOWN,
}

keys_holder :: proc(pome: ^Pome) -> Keys {
    switch {
    case pome.linking:
        return .Links
    case pome.command_line.typing:
        return .Command_Line
    }
    return .View
}

// Link mode: arrows light the nearest link that way, among the pane's while the command line is
// typed in, else the shown view's; enter follows the lit one and leaves, escape leaves. Any other
// key, or a click, leaves and goes on as if the mode were never on.
links_take :: proc(pome: ^Pome) {
    if keys_holder(pome) != .Links {
        return
    }
    presses := ui.navigation_presses(pome)
    for key, direction in ARROWS {
        for _ in 0 ..< presses[key] {
            link_light(pome, direction)
        }
        ui.navigation_take(pome, key)
    }
    switch {
    case presses[.ENTER] > 0:
        ui.navigation_take(pome, .ENTER)
        host.line_start(pome, "follow_link")
        links_leave(pome)
    case presses[.ESCAPE] > 0:
        ui.navigation_take(pome, .ESCAPE)
        links_leave(pome)
    case ui.non_modifier_key_pressed(pome) || pome.ctx.mouse_pressed_bits != {}:
        links_leave(pome)
    }
}

links_enter :: proc(pome: ^Pome) {
    pome.linking, pome.lit = true, nil
}

@(private = "file")
links_leave :: proc(pome: ^Pome) {
    pome.linking, pome.lit = false, nil
}
