package pearuser

import ui "../../libsc2ui/src"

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

// t0 counts as a terminal.
@(private = "file")
bind_counts :: proc(pearuser: ^Pearuser, bind: Bind) -> bool {
    view, scoped := bind.scope.(View_Kind)
    if !scoped {
        return true
    }
    switch index in pearuser.shown {
    case T0:
        return view == .Terminal
    case Tab_Index:
        tab_view_kind, has_view := tab_view(&pearuser.tabs[index])
        return has_view && view == tab_view_kind
    }
    return false
}
