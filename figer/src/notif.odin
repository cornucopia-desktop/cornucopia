// :notif, what has arrived, from kippsrv's notif/<id> facts, newest last; critical ones in the urgent
// color. Showing it marks all read; the query filters on the summary and the app. Enter opens one in
// place: its whole body, then Open, which runs its exec= and dismisses it, and Dismiss.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"

NOTIF_INDENT :: 4

Notif_Head :: struct {
    topic: string,
}

Notif_Body :: struct {
    line: string,
}

Notif_Open :: struct {
    topic: string,
}

Notif_Dismiss :: struct {
    topic: string,
}

// Each row the area shows; the cursor stops on all but a body's lines.
Notif_Row :: union {
    Notif_Head,
    Notif_Body,
    Notif_Open,
    Notif_Dismiss,
}

// What notif_rows was made from, and how many notifications it has.
Notif_Made :: struct {
    takes:          int,  // kippsrv_takes then; 0 to make them again
    query:          Text,
    columns:        int,
    matched, total: int,
}

notif_rows: [dynamic]Notif_Row
notif_made: Notif_Made
notif_lines: virtual.Arena      // the bodies' lines, until the rows are made again
notif_opened: map[string]bool   // by topic, so one stays open while others come and go
notif_cursor: int               // a row of notif_rows
notif_scroll: int               // the first row shown
notif_marked: bool              // notif/request action=read went out

@(init)
notif_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"notif", Drawn{notif_frame}, false})
}

notif_frame :: proc(figer: ^Figer, query: string) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    if !notif_marked {
        notif_marked = kippsrv_publish("notif/request", "action=read")
    }
    mu.layout_row(ctx, {-1}, i32(area_rows(figer)))
    area := mu.layout_next(ctx)
    columns := int(area.w) - NOTIF_INDENT
    if notif_made.takes != kippsrv_takes || notif_made.columns != columns || text_string(&notif_made.query) != query {
        notif_rows_make(query, columns)
    }
    rows := notif_rows[:]
    matched, total := notif_made.matched, notif_made.total
    waiting := "nothing waiting"
    if total > 0 {
        waiting = matched == total ? fmt.tprintf("%d waiting", total) : fmt.tprintf("%d of %d match", matched, total)
    }
    mu.draw_text(ctx, nil, waiting, {area.x, area.y}, ui.color(colors[3]))

    height := max(int(area.h) - 2, 1)
    presses := ui.navigation_presses(figer)
    notif_cursor = notif_stop(rows, notif_cursor, presses[.DOWN] > 0 ? 1 : presses[.UP] > 0 ? -1 : 0)
    notif_scroll = clamp(notif_scroll, notif_cursor - height + 1, notif_cursor)
    chosen := presses[.ENTER] > 0
    for index in notif_scroll ..< min(notif_scroll + height, len(rows)) {
        line := mu.Rect{area.x, area.y + 2 + i32(index - notif_scroll), area.w, 1}
        if _, body := rows[index].(Notif_Body); !body && .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, line) {
            notif_cursor, chosen = index, true
        }
        notif_row_draw(figer, rows[index], line, index == notif_cursor)
    }
    if chosen && notif_cursor < len(rows) {
        notif_choose(figer, rows[notif_cursor])
    }
}

// The notif/ topics the query matches, by id, and how many there are in all.
notif_topics :: proc(query: string) -> (topics: []string, total: int) {
    Match :: struct {
        id:    int,
        topic: string,
    }
    matched := make([dynamic]Match, context.temp_allocator)
    wanted := strings.to_lower(query, context.temp_allocator)
    for topic, payload in kippsrv.facts {
        if !strings.has_prefix(topic, "notif/") {
            continue
        }
        total += 1
        haystack := strings.concatenate({kipp.value(payload, "summary"), "\n", kipp.value(payload, "app")}, context.temp_allocator)
        if strings.contains(strings.to_lower(haystack, context.temp_allocator), wanted) {
            id, _ := strconv.parse_int(topic[len("notif/"):])
            append(&matched, Match{id, topic})
        }
    }
    slice.sort_by(matched[:], proc(first, second: Match) -> bool { return first.id < second.id })
    topics = make([]string, len(matched), context.temp_allocator)
    for match, index in matched {
        topics[index] = match.topic
    }
    return topics, total
}

// A head per notification, and under an opened one its body, Open when it has an exec=, and Dismiss.
notif_rows_make :: proc(query: string, columns: int) {
    topics, total := notif_topics(query)
    notif_made = {takes = kippsrv_takes, columns = columns, matched = len(topics), total = total}
    notif_made.query.length = copy(notif_made.query.buffer[:], query)
    clear(&notif_rows)
    virtual.arena_free_all(&notif_lines)
    for topic in topics {
        append(&notif_rows, Notif_Head{topic})
        if !notif_opened[topic] {
            continue
        }
        payload := kippsrv.facts[topic]
        for line in text_wrap(kipp.value(payload, "body"), columns, virtual.arena_allocator(&notif_lines)) {
            append(&notif_rows, Notif_Body{line})
        }
        if kipp.value(payload, "exec") != "" {
            append(&notif_rows, Notif_Open{topic})
        }
        append(&notif_rows, Notif_Dismiss{topic})
    }
}

// The row the cursor stops on from row, step rows at a time past a body's lines; row when there is none.
// A step of 0 off a body's line, as when rows above it go, walks up to its head.
notif_stop :: proc(rows: []Notif_Row, row, step: int) -> int {
    from := clamp(row, 0, max(len(rows) - 1, 0))
    direction := step != 0 ? step : -1
    for next := from + step; next >= 0 && next < len(rows); next += direction {
        if _, body := rows[next].(Notif_Body); !body {
            return next
        }
    }
    return from
}

notif_row_draw :: proc(figer: ^Figer, row: Notif_Row, line: mu.Rect, under_cursor: bool) {
    ctx := figer.ctx
    colors := ui.palette(figer)
    if under_cursor {
        mu.draw_rect(ctx, line, ctx.style.colors[.SELECTION_BG])
    }
    text := ctx.style.colors[.TEXT]
    indented := mu.Vec2{line.x + NOTIF_INDENT, line.y}
    switch row in row {
    case Notif_Head:
        payload := kippsrv.facts[row.topic]
        app := kipp.value(payload, "app")
        ink := kipp.value(payload, "urgency") == "critical" ? ui.color(colors[8]) : text
        mu.draw_text(ctx, nil, notif_opened[row.topic] ? "▾" : "▸", {line.x, line.y}, text)
        app_at := line.x + line.w - ctx.text_width(nil, app)
        mu.draw_text(ctx, nil, ui.label_cut(kipp.value(payload, "summary"), int(app_at - line.x - 4)), {line.x + 2, line.y}, ink)
        mu.draw_text(ctx, nil, app, {app_at, line.y}, ui.color(colors[3]))
    case Notif_Body:
        mu.draw_text(ctx, nil, row.line, indented, text)
    case Notif_Open:
        mu.draw_text(ctx, nil, "Open", indented, text)
        exec := kipp.value(kippsrv.facts[row.topic], "exec")
        mu.draw_text(ctx, nil, ui.label_cut(exec, int(line.w) - NOTIF_INDENT - 6), {indented.x + 6, line.y}, ui.color(colors[3]))
    case Notif_Dismiss:
        mu.draw_text(ctx, nil, "Dismiss", indented, text)
    }
}

notif_choose :: proc(figer: ^Figer, row: Notif_Row) {
    switch row in row {
    case Notif_Head:
        stored := row.topic in notif_opened ? row.topic : strings.clone(row.topic)
        notif_opened[stored] = !notif_opened[row.topic]
        notif_made.takes = 0
    case Notif_Body:
    case Notif_Open:
        ui.shell_detach(kipp.value(kippsrv.facts[row.topic], "exec"))
        notif_dismiss(figer, row.topic)
        ui.quit(figer)
    case Notif_Dismiss:
        notif_dismiss(figer, row.topic)
    }
}

notif_dismiss :: proc(figer: ^Figer, topic: string) {
    if !kippsrv_publish("notif/request", "action=close", fmt.tprintf("id=%s", topic[len("notif/"):])) {
        say(figer, "kippsrv is not running, so nothing was dismissed")
    }
}

// text in lines of at most columns cells, broken at a space where one is; a newline breaks too.
text_wrap :: proc(text: string, columns: int, allocator: runtime.Allocator) -> []string {
    lines := make([dynamic]string, allocator)
    paragraphs := text
    for paragraph in strings.split_lines_iterator(&paragraphs) {
        line := strings.builder_make(allocator)
        filled := 0
        words := paragraph
        for word in strings.fields_iterator(&words) {
            width := int(ui.text_width(nil, word))
            if strings.builder_len(line) > 0 && filled + 1 + width > columns {
                append(&lines, strings.to_string(line))
                line = strings.builder_make(allocator)
                filled = 0
            }
            if strings.builder_len(line) > 0 {
                strings.write_byte(&line, ' ')
                filled += 1
            }
            strings.write_string(&line, word)
            filled += width
        }
        append(&lines, strings.to_string(line))
    }
    return lines[:]
}
