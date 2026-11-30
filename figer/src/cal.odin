// :cal, the month with today lit, and how much of the year has gone. Left and right walk the months.
package figer

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

CAL_MONTHS :: [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
CAL_DAYS :: [7]string{"Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"}
CAL_COLUMNS :: 20      // seven days of two cells, one between each
CAL_ROWS :: 10         // the title, the weekdays, six weeks, a gap and the year
CAL_BAR_COLUMNS :: 10

cal_months_away: int  // the month shown, counted from this one

@(init)
cal_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"cal", Drawn{cal_frame}, false})
}

cal_frame :: proc(figer: ^Figer, query: string) {
    ctx := figer.ctx
    presses := ui.navigation_presses(figer)
    cal_months_away += presses[.RIGHT] - presses[.LEFT]
    mu.layout_row(ctx, {-1}, i32(area_rows(figer)))
    area := mu.layout_next(ctx)
    now := libc.time(nil)
    today := libc.localtime(&now)^
    shown := cal_day(int(today.tm_year) + 1900, int(today.tm_mon) + cal_months_away, 1)
    corner := mu.Vec2{area.x + (area.w - CAL_COLUMNS) / 2, area.y + (area.h - CAL_ROWS) / 2}
    cal_month_draw(figer, corner, shown, today)
    cal_year_draw(figer, {corner.x, corner.y + CAL_ROWS - 1}, today)
}

// Noon, so a clock change either side of it is still the day asked for; mktime carries a month or a
// day out of range into the next.
cal_day :: proc(year, month, day: int) -> libc.tm {
    fields := libc.tm{tm_year = i32(year - 1900), tm_mon = i32(month), tm_mday = i32(day), tm_hour = 12, tm_isdst = -1}
    libc.mktime(&fields)
    return fields
}

cal_month_draw :: proc(figer: ^Figer, corner: mu.Vec2, shown, today: libc.tm) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    year, month := int(shown.tm_year) + 1900, int(shown.tm_mon)
    months := CAL_MONTHS
    title := fmt.tprintf("%s %d", months[month], year)
    mu.draw_text(ctx, nil, title, {corner.x + (CAL_COLUMNS - ctx.text_width(nil, title)) / 2, corner.y}, ui.color(colors[0xD]))
    days := CAL_DAYS
    for name, weekday in days {
        mu.draw_text(ctx, nil, name, {corner.x + i32(weekday) * 3, corner.y + 1}, ui.color(colors[3]))
    }
    lead := (int(shown.tm_wday) + 6) % 7                  // Monday at 0
    last := int(cal_day(year, month + 1, 0).tm_mday)     // day 0 of the next month is this one's last
    this_month := shown.tm_year == today.tm_year && shown.tm_mon == today.tm_mon
    for day in 1 ..= last {
        place := lead + day - 1
        at := mu.Vec2{corner.x + i32(place % 7) * 3, corner.y + 2 + i32(place / 7)}
        ink := colors[5]
        if this_month && day == int(today.tm_mday) {
            mu.draw_rect(ctx, {at.x, at.y, 2, 1}, ui.color(colors[0xD]))
            ink = colors[0]
        }
        mu.draw_text(ctx, nil, fmt.tprintf("%2d", day), at, ui.color(ink))
    }
}

// Whole days gone over the days in the year: 1 January is 0%, 31 December 100%.
cal_year_draw :: proc(figer: ^Figer, corner: mu.Vec2, today: libc.tm) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    gone := f64(today.tm_yday) / f64(cal_day(int(today.tm_year) + 1900, 11, 31).tm_yday)
    filled := int(gone * CAL_BAR_COLUMNS + 0.5)
    percent := fmt.tprintf("%d%%", int(gone * 100 + 0.5))
    mu.draw_text(ctx, nil, fmt.tprintf("%d", int(today.tm_year) + 1900), corner, ui.color(colors[3]))
    mu.draw_text(ctx, nil, strings.repeat("━", filled, context.temp_allocator), {corner.x + 5, corner.y}, ui.color(colors[0xD]))
    mu.draw_text(ctx, nil, strings.repeat("━", CAL_BAR_COLUMNS - filled, context.temp_allocator), {corner.x + 5 + i32(filled), corner.y}, ui.color(colors[2]))
    mu.draw_text(ctx, nil, percent, {corner.x + CAL_COLUMNS - ctx.text_width(nil, percent), corner.y}, ui.color(colors[3]))
}
