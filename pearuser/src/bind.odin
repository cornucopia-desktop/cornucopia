package pearuser

import ui "libs:libsc2ui/src"
import "dialog"
import "grammar"
import "host"

// The first bind whose chord was pressed this tick, where it counts, runs its line once a press,
// repeats included; its keys go no further. While a listing renames, text binds count too, after
// rename's own: the text ops act on every name typed in.
binds_take :: proc(pearuser: ^Pearuser) {
    shown, has_view := shown_view(pearuser)
    for bind in pearuser.settings.binds {
        if bind_counts(pearuser, bind, shown, has_view) && host.bind_run(pearuser, bind) {
            return
        }
    }
    if !has_view || shown != .Rename {
        return
    }
    for bind in pearuser.settings.binds {
        if view, scoped := bind_view(bind); scoped && view == .Text && bind_counts(pearuser, bind, .Text, true) && host.bind_run(pearuser, bind) {
            return
        }
    }
}

// A chord without alt or ctrl never steals what is typed: never while a field is typed in, and
// while the area shows something that takes typed text, only in a bind for that view, for a key
// that types no character, while the area has the keys.
@(private = "file")
bind_counts :: proc(pearuser: ^Pearuser, bind: host.Bind, shown: View_Kind, has_view: bool) -> bool {
    if !bind_in_scope(pearuser, bind, shown, has_view) {
        return false
    }
    _, scoped := bind_view(bind)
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
bind_in_scope :: proc(pearuser: ^Pearuser, bind: host.Bind, shown: View_Kind, has_view: bool) -> bool {
    switch bind.scope.key {
    case "":
        return true
    case "view":
        view, _ := bind_view(bind)
        return has_view && shown == view
    case "request":
        request, answering := pearuser.request.?
        return answering && dialog.KIND_NAMES[request.ask.kind] == bind.scope.word
    }
    return false
}

// The view a bind is scoped to, when it names one.
@(private = "file")
bind_view :: proc(bind: host.Bind) -> (view: View_Kind, ok: bool) {
    if bind.scope.key != "view" {
        return
    }
    for name, kind in VIEW_NAMES {
        if name == bind.scope.word {
            return kind, true
        }
    }
    return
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
