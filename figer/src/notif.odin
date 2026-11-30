// :notif, what has arrived, from kippsrv's notif/<id> facts.
package figer

import "base:runtime"

@(init)
notif_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"notif", Drawn{notif_frame}, false})
}

// (hole notif-home :tags (figer pre-release) :sev gap :needs figer-facts) :notif draws nothing; it takes currant's notifications popup (git show ce54c0f:currant/src/popups/notifications.c): newest last, the query filters on summary and app, the selected one's body, opening marks all read, Return runs exec= and dismisses, Delete dismisses.
notif_frame :: proc(figer: ^Figer, query: string) {
}
