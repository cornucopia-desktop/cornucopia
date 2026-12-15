package pearuser

import ui "libs:libsc2ui/src"
import "dialog"
import "grammar"
import "host"

// The first bind whose chord was pressed this tick, where it counts, runs its line once a press,
// repeats included; its keys go no further. While a listing renames, text binds count too, after
// rename's own: the text ops act on every name typed in.
// (hole host-binds :tags (extract pearuser pome) :sev gap) binds_take and bind_counts read pearuser's panes, fields and shown view; binds_take(^Host) with an app hook for whether a scope counts and whether the area takes typed text; the Lua group binds moves to the global host with it.
binds_take :: proc(pearuser: ^Pearuser) {
    shown, has_view := shown_view(pearuser)
    for bind in pearuser.configuration.binds {
        if bind_run(pearuser, bind, shown, has_view) {
            return
        }
    }
    if !has_view || shown != .Rename {
        return
    }
    for bind in pearuser.configuration.binds {
        if scope, scoped := bind.scope.(View_Kind); scoped && scope == .Text && bind_run(pearuser, bind, .Text, true) {
            return
        }
    }
}

// Runs its line if its chord was pressed and it counts in shown.
@(private = "file")
bind_run :: proc(pearuser: ^Pearuser, bind: Bind, shown: View_Kind, has_view: bool) -> bool {
    presses := ui.chord_presses(pearuser, bind.chord)
    if presses == 0 || !bind_counts(pearuser, bind, shown, has_view) {
        return false
    }
    ui.input_take(pearuser)
    for _ in 0 ..< presses {
        host.line_start(pearuser, bind.line)
    }
    return true
}

// A chord without alt or ctrl never steals what is typed: never while a field is typed in, and
// while the area shows something that takes typed text, only in a bind for that view, for a key
// that types no character, while the area has the keys.
@(private = "file")
bind_counts :: proc(pearuser: ^Pearuser, bind: Bind, shown: View_Kind, has_view: bool) -> bool {
    if !bind_in_scope(pearuser, bind, shown, has_view) {
        return false
    }
    _, scoped := bind.scope.(View_Kind)
    switch {
    case bind.chord.modifiers & {.Alt, .Ctrl} != {}:
        return true
    case pearuser.path_bar.field.typing || pearuser.command_line.typing || request_name_typing(pearuser):
        return false
    case !area_typed(pearuser):
        return true
    case pearuser.pane != .Area:
        return !scoped
    }
    return scoped && !ui.key_is_character(bind.chord.scancode)
}

// Whether its view or file dialog, if it names one, is the shown one or the one being answered.
bind_in_scope :: proc(pearuser: ^Pearuser, bind: Bind, shown: View_Kind, has_view: bool) -> bool {
    switch scope in bind.scope {
    case Everywhere:
        return true
    case View_Kind:
        return has_view && shown == scope
    case dialog.Kind:
        request, answering := pearuser.request.?
        return answering && request.ask.kind == scope
    }
    return false
}

// Whether the area shows something that takes typed text: text, a .conf file, a terminal, names
// being renamed or the grammar tab's filter.
@(private = "file")
area_typed :: proc(pearuser: ^Pearuser) -> bool {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if _, is_grammar := pearuser.tabs[index].body.(grammar.Grammar); is_grammar {
            return true
        }
    }
    view, has_view := shown_view(pearuser)
    return has_view && (view == .Text || view == .Conf || view == .Terminal || view == .Rename)
}
