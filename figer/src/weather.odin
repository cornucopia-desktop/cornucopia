// :weather, kippsrv's weather/now over the three days of weather/day/*.
package figer

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time/datetime"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

WEATHER_COLUMNS :: 42
WEATHER_ROWS :: 8   // place, a gap, now, wind, a rule, three days
WEATHER_DAYS :: 3

@(init)
weather_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"weather", Drawn{weather_frame}, false})
}

weather_frame :: proc(figer: ^Figer, query: string) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    mu.layout_row(ctx, {-1}, i32(area_rows(figer)))
    area := mu.layout_next(ctx)
    corner := mu.Vec2{area.x + (area.w - WEATHER_COLUMNS) / 2, area.y + (area.h - WEATHER_ROWS) / 2}
    now, known := kippsrv.facts["weather/now"]
    if !known {
        mu.draw_text(ctx, nil, "Weather", corner, ui.color(colors[0xD]))
        mu.draw_text(ctx, nil, "Nothing yet", {corner.x, corner.y + 2}, ui.color(colors[3]))
        return
    }
    weather_now_draw(figer, corner, now)
    rule := strings.repeat("─", WEATHER_COLUMNS, context.temp_allocator)
    mu.draw_text(ctx, nil, rule, {corner.x, corner.y + 4}, ui.color(colors[3]))
    for day in 1 ..= WEATHER_DAYS {
        if payload, found := kippsrv.facts[fmt.tprintf("weather/day/%d", day)]; found {
            weather_day_draw(figer, {corner.x, corner.y + 4 + i32(day)}, payload)
        }
    }
}

weather_now_draw :: proc(figer: ^Figer, corner: mu.Vec2, now: string) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    words := kipp.value(now, "words")
    mu.draw_text(ctx, nil, kipp.value(now, "place"), corner, ui.color(colors[0xD]))
    mu.draw_text(ctx, nil, words, {corner.x + WEATHER_COLUMNS - ctx.text_width(nil, words), corner.y}, ui.color(colors[3]))
    temperature := fmt.tprintf("%s°%s", kipp.value(now, "temp"), kipp.value(now, "degrees"))
    mu.draw_text(ctx, nil, kipp.value(now, "glyph"), {corner.x, corner.y + 2}, ui.color(colors[0xD]))
    mu.draw_text(ctx, nil, temperature, {corner.x + 3, corner.y + 2}, ui.color(colors[5]))
    feels := fmt.tprintf("feels %s°", kipp.value(now, "feels"))
    mu.draw_text(ctx, nil, feels, {corner.x + 5 + ctx.text_width(nil, temperature), corner.y + 2}, ui.color(colors[3]))
    wind := fmt.tprintf("wind %s %s · humidity %s%%", kipp.value(now, "wind"), kipp.value(now, "speed"), kipp.value(now, "humidity"))
    mu.draw_text(ctx, nil, wind, {corner.x, corner.y + 3}, ui.color(colors[3]))
}

weather_day_draw :: proc(figer: ^Figer, corner: mu.Vec2, day: string) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    high := fmt.tprintf("%s°", kipp.value(day, "high"))
    low := fmt.tprintf("%s°", kipp.value(day, "low"))
    mu.draw_text(ctx, nil, weather_weekday(kipp.value(day, "date")), corner, ui.color(colors[5]))
    mu.draw_text(ctx, nil, kipp.value(day, "glyph"), {corner.x + WEATHER_COLUMNS - 12, corner.y}, ui.color(colors[0xD]))
    mu.draw_text(ctx, nil, high, {corner.x + WEATHER_COLUMNS - ctx.text_width(nil, high) - ctx.text_width(nil, low) - 3, corner.y}, ui.color(colors[5]))
    mu.draw_text(ctx, nil, low, {corner.x + WEATHER_COLUMNS - ctx.text_width(nil, low), corner.y}, ui.color(colors[3]))
}

// "Monday" from YYYY-MM-DD; the date as it came when it is not one.
weather_weekday :: proc(date: string) -> string {
    parts := strings.split(date, "-", context.temp_allocator)
    if len(parts) != 3 {
        return date
    }
    year, year_ok := strconv.parse_int(parts[0])
    month, month_ok := strconv.parse_int(parts[1])
    day, day_ok := strconv.parse_int(parts[2])
    if !year_ok || !month_ok || !day_ok {
        return date
    }
    ordinal, invalid := datetime.components_to_ordinal(year, month, day)
    if invalid != nil {
        return date
    }
    return fmt.tprint(datetime.day_of_week(ordinal))
}
