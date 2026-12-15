package pearuser

import "text"

// The shown text's completion list takes its keys while the area has them and no field is typed
// in, as a text bind would count.
completion_keys_take :: proc(pearuser: ^Pearuser) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab || pearuser.pane != .Area || pearuser.path_bar.field.typing || pearuser.command_line.typing {
        return
    }
    if shown, is_text := tab_text(&pearuser.tabs[index]); is_text {
        text.completion_keys_take(pearuser, shown)
    }
}
