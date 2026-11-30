// :weather, kippsrv's weather/now over the days of weather/day/*.
package figer

import "base:runtime"

@(init)
weather_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"weather", Drawn{weather_frame}, false})
}

// (hole weather-home :tags (figer pre-release) :sev gap :needs figer-facts) :weather draws nothing; it takes currant's weather popup (git show ce54c0f:currant/src/popups/weather.c): now, then the three days after today by weekday.
weather_frame :: proc(figer: ^Figer, query: string) {
}
