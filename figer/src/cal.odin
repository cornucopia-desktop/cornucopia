// :cal, the month and how much of the year has gone.
package figer

import "base:runtime"

@(init)
cal_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"cal", Drawn{cal_frame}})
}

// (hole cal-home :tags (figer pre-release) :sev gap) :cal draws nothing; it takes currant's calendar popup (git show ce54c0f:currant/src/popups/calendar.c): the month's grid with today lit, the year's bar, left and right walk the months.
cal_frame :: proc(figer: ^Figer, query: string) {
}
