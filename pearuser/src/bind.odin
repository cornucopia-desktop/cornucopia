package pearuser

import ui "figlibs:libsc2ui/src"
import "grammar"

// The first bind whose chord was pressed this tick, where it counts, runs its line once a press,
// repeats included; its keys go no further.
binds_take :: proc(pearuser: ^Pearuser) {
    for bind in pearuser.configuration.binds {
        presses := ui.chord_presses(pearuser, bind.chord)
        if presses > 0 && bind_counts(pearuser, bind) {
            ui.input_take(pearuser)
            for _ in 0 ..< presses {
                line_start(pearuser, bind.line)
            }
            return
        }
    }
}

// A chord without alt or ctrl never steals what is typed: never while a field is typed in, and
// while the area shows something that takes typed text, only in a bind for that view, for a key
// that types no character, while the area has the keys.
@(private = "file")
bind_counts :: proc(pearuser: ^Pearuser, bind: Bind) -> bool {
    view, scoped := bind.scope.(View_Kind)
    if scoped {
        shown, has_view := shown_view(pearuser)
        if !has_view || shown != view {
            return false
        }
    }
    switch {
    case bind.chord.modifiers & {.Alt, .Ctrl} != {}:
        return true
    case pearuser.path_bar.field.typing || pearuser.command_line.typing:
        return false
    case !area_typed(pearuser):
        return true
    case pearuser.pane != .Area:
        return !scoped
    }
    return scoped && !ui.key_is_character(bind.chord.scancode)
}

// Whether the area shows something that takes typed text: text, a .conf file, a terminal or the
// grammar tab's filter.
@(private = "file")
area_typed :: proc(pearuser: ^Pearuser) -> bool {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if _, is_grammar := pearuser.tabs[index].body.(grammar.Grammar); is_grammar {
            return true
        }
    }
    view, has_view := shown_view(pearuser)
    return has_view && (view == .Text || view == .Conf || view == .Terminal)
}
