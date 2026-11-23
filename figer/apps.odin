// :apps, the default home: the apps, and the home names while the query starts with ':'.
package figer

import "base:runtime"
import ui "../libsc2ui"
import mu "../vendor/microui"

apps_list: ui.List

@(init)
apps_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"apps", apps_frame})
}

// (hole home-apps :tags figer :needs frame-draw) no apps read from .desktop files; the list is empty and enter starts nothing.
apps_frame :: proc(figer: ^Figer, query: string) {
    mu.layout_row(figer.ctx, {-1}, -1)
    ui.list(figer, &apps_list, 0, proc(app: ^ui.App, index: int) -> ui.Item {
        return {}
    })
}
