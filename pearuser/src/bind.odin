package pearuser

import "core:fmt"
import ui "../../libsc2ui/src"
import "listing"
import "terminal"

// The first bind whose chord went down this tick, where it counts, runs; its keys go no further.
binds_take :: proc(pearuser: ^Pearuser) {
    for bind in pearuser.configuration.binds {
        if bind_counts(pearuser, bind) && ui.chord_went_down(pearuser, bind.chord) {
            ui.input_take(pearuser)
            bind_run(pearuser, bind.call)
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

// (hole binds :tags pearuser :sev gap :needs (line-run)) a bind's (:action) or (:send) runs nothing.
@(private = "file")
bind_run :: proc(pearuser: ^Pearuser, call: Bind_Call) {
    switch called in call {
    case Bind_Action, Bind_Send:
        say(pearuser, "lines do not run yet")
    case Bind_Stage:
        command_line_open(pearuser, string(called))
    case Bind_Tab:
        if int(called) <= len(pearuser.tabs) {
            pearuser.shown = Tab_Index(called - 1)
        }
    case Verb:
        verb_run(pearuser, called)
    }
}

@(private = "file")
verb_run :: proc(pearuser: ^Pearuser, verb: Verb) {
    index, is_tab := pearuser.shown.(Tab_Index)
    switch verb {
    case .T0:
        pearuser.shown = T0{}
    case .Lock:
        if is_tab {
            pearuser.tabs[index].locked = !pearuser.tabs[index].locked
        }
    case .New_Tab:
        tab_open(pearuser, pearuser.workspace)
    case .Open_In_Tab:
        if !is_tab {
            return
        }
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            if path, ok := listing.cursor_path(shown); ok {
                tab_open(pearuser, path)
            }
        }
    case .Workspace:
        if !is_tab {
            return
        }
        folder, ok := tab_folder(&pearuser.tabs[index])
        if !ok {
            say(pearuser, "this tab has no folder")
            return
        }
        if refusal, refused := terminal.go(&pearuser.t0, folder).?; refused {
            say(pearuser, fmt.tprintf("t0 cannot cd: %s", terminal.REFUSAL_TEXTS[refusal]))
        }
    case .Command_Line:
        command_line_open(pearuser, "")
    case .Grammars:
        grammars_show(pearuser)
    case .Back:
        history_step(pearuser, listing.back)
    case .Forward:
        history_step(pearuser, listing.forward)
    }
}
