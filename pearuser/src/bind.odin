package pearuser

import ui "figlibs:libsc2ui/src"
import "grammar"

// The first bind whose chord went down this tick, where it counts, runs its line; its keys go no
// further.
binds_take :: proc(pearuser: ^Pearuser) {
    for bind in pearuser.configuration.binds {
        if bind_counts(pearuser, bind) && ui.chord_went_down(pearuser, bind.chord) {
            ui.input_take(pearuser)
            line_parse_run(pearuser, bind.line)
            return
        }
    }
}

// A chord without alt or ctrl counts only while nothing that takes typed text has the keys.
@(private = "file")
bind_counts :: proc(pearuser: ^Pearuser, bind: Bind) -> bool {
    if bind.chord.modifiers & {.Alt, .Ctrl} == {} && keys_typed(pearuser) {
        return false
    }
    view, scoped := bind.scope.(View_Kind)
    if !scoped {
        return true
    }
    shown, has_view := shown_view(pearuser)
    return has_view && shown == view
}

// Whether the keys go to something that takes typed text: a field being typed in, or the area
// while it shows text, a .conf file, a terminal or the grammar tab's filter.
@(private = "file")
keys_typed :: proc(pearuser: ^Pearuser) -> bool {
    if pearuser.path_bar.field.typing || pearuser.command_line.typing {
        return true
    }
    if pearuser.pane != .Area {
        return false
    }
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if _, is_grammar := pearuser.tabs[index].body.(grammar.Grammar); is_grammar {
            return true
        }
    }
    view, has_view := shown_view(pearuser)
    return has_view && (view == .Text || view == .Conf || view == .Terminal)
}
