// :tray ITEM, a tray item's menu, from kippsrv's tray/<item>/menu/<id> facts.
package figer

import "base:runtime"

@(init)
tray_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"tray", Drawn{tray_frame}, false})
}

// (hole tray-home :tags (figer pre-release) :sev gap :needs figer-facts) :tray draws nothing; it takes currant's tray menu popup (git show ce54c0f:currant/src/popups/tray-menu.c): the query names the item, a level per submenu opened, entries clicked through tray/request.
tray_frame :: proc(figer: ^Figer, query: string) {
}
