// figbar: fig's status bar. One row on the top edge, as old fig's wweft bar: the tags that hold
// something and the shown ones on the left, the date fixed in the centre, the tray and the
// notification mark on the right, dots between. Everything comes from kippsrv.
//
//     figbar [SOCKET]    kippsrv's socket; $XDG_RUNTIME_DIR/kippsrv.sock when none
package figbar

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import kipp "../libkipp"
import ui "../libsc2ui"
import "../libsc2ui/sc2"
import mu "../vendor/microui"

TAG_COUNT :: 9
CLOCK :: "%a %d %b   %H:%M"
FILL :: "·"

// base16 roles, as libsc2ui's colors_from_palette names them
BACKGROUND :: 0x0
BAR :: 0x1
SELECTION :: 0x2
DIM :: 0x4
TEXT :: 0x5
ATTENTION :: 0x8
ACCENT :: 0xD

Figbar :: struct {
    using app: ui.App,
    source:    Source,
}

Tag :: struct {
    shown_here, shown_elsewhere, occupied, urgent: bool,  // here is the focused monitor
}

main :: proc() {
    path := len(os.args) > 1 ? os.args[1] : fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    figbar := Figbar {
        app = {app_id = "figbar", surface = {kind = sc2.SURFACE_PANEL, position = sc2.POSITION_TOP, rows = 1}, frame = frame},
    }
    source_open(&figbar.source, path)
    ui.reader_start(&figbar, minute_wait)
    os.exit(ui.run(&figbar))
}

// On a reader thread: wakes the bar at each new minute, for the clock.
minute_wait :: proc(figbar: ^Figbar) -> bool {
    minute := i64(time.Minute)
    time.sleep(time.Duration(minute - time.to_unix_nanoseconds(time.now()) % minute))
    return true
}

frame :: proc(app: ^ui.App) {
    figbar := (^Figbar)(app)
    source_take(&figbar.source)
    colors := ui.palette(app)
    columns := i32(app.screen.columns)
    mu.draw_rect(app.ctx, {0, 0, columns, 1}, ui.color(colors[BAR]))

    left := tags_draw(figbar, colors)
    clock := clock_text()
    clock_at := (columns - ui.text_width(nil, clock)) / 2
    pressed, clock_end := piece(app, "clock", clock_at, clock, colors[TEXT], colors[BAR])
    // (hole bar-calendar :tags bar) no calendar popup; a left click on the date should start it, under the date.
    _ = pressed
    right := right_draw(figbar, colors, columns - 1)

    // One blank cell either side of a run, so the dots never touch the text.
    dots(app, left + 1, clock_at - 1, colors[DIM])
    dots(app, clock_end + 1, right - 1, colors[DIM])
}

// A label at column; the mouse buttons pressed on it this tick, and the column after it.
piece :: proc(app: ^ui.App, name: string, column: i32, text: string, ink, background: u32) -> (pressed: mu.Mouse_Set, end: i32) {
    rect := mu.Rect{column, 0, ui.text_width(nil, text), 1}
    id := mu.get_id(app.ctx, name)
    mu.update_control(app.ctx, id, rect)
    mu.draw_rect(app.ctx, rect, ui.color(background))
    mu.draw_text(app.ctx, nil, text, {column, 0}, ui.color(ink))
    if app.ctx.hover_id == id {
        pressed = app.ctx.mouse_pressed_bits
    }
    return pressed, column + rect.w
}

// The fill glyph from one column up to another, touching neither.
dots :: proc(app: ^ui.App, from, to: i32, ink: u32) {
    for column in from ..< to {
        mu.draw_text(app.ctx, nil, FILL, {column, 0}, ui.color(ink))
    }
}

// The date and time; the day without its leading zero.
clock_text :: proc() -> string {
    now := libc.time(nil)
    buffer: [64]u8
    length := libc.strftime(raw_data(buffer[:]), len(buffer), CLOCK, libc.localtime(&now))
    text := string(buffer[:length])
    if len(text) > 4 && text[4] == '0' {
        text = strings.concatenate({text[:4], text[5:]}, context.temp_allocator)
    }
    return fmt.tprintf(" %s ", text)
}

// ------------------------------------------------------------------ tags

// Tags are shared by every monitor (ws.md decision 1), so one row shows them all: each from its
// tag/<monitor>/<n> facts, shown_here when it is on the monitor that has the focus.
tags_read :: proc(facts: map[string]string) -> (tags: [TAG_COUNT + 1]Tag) {
    focused := kipp.value(facts["focus"] or_else "", "mon")
    for topic, payload in facts {
        if !strings.has_prefix(topic, "tag/") {
            continue
        }
        slash := strings.last_index_byte(topic, '/')
        number, valid := strconv.parse_int(topic[slash + 1:])
        if !valid || number < 1 || number > TAG_COUNT {
            continue
        }
        tag := &tags[number]
        here := topic[len("tag/"):slash] == focused
        states := kipp.value(payload, "state")
        for state in strings.split_iterator(&states, ",") {
            switch state {
            case "focused":  if here { tag.shown_here = true } else { tag.shown_elsewhere = true }
            case "occupied": tag.occupied = true
            case "urgent":   tag.urgent = true
            }
        }
    }
    return
}

// The tags that hold something or are shown, from column 1; a click shows one. Answers the
// column after the last.
tags_draw :: proc(figbar: ^Figbar, colors: [16]u32) -> i32 {
    tags := tags_read(figbar.source.facts)
    column := i32(1)
    for tag, number in tags {
        if !(tag.occupied || tag.shown_here || tag.shown_elsewhere) {
            continue
        }
        ink, background := colors[DIM], colors[BAR]
        switch {
        case tag.urgent:          ink, background = colors[BACKGROUND], colors[ATTENTION]
        case tag.shown_here:      ink, background = colors[BACKGROUND], colors[ACCENT]
        case tag.shown_elsewhere: ink, background = colors[TEXT], colors[SELECTION]
        }
        pressed: mu.Mouse_Set
        pressed, column = piece(&figbar.app, fmt.tprintf("tag %d", number), column, fmt.tprintf(" %d ", number), ink, background)
        if .LEFT in pressed {
            source_publish(&figbar.source, "oranger/tag", fmt.tprintf("tag=%d", number))
        }
    }
    return column
}

// ------------------------------------------------- the tray and the mark

// Leftward from end: the notification mark, then the tray's icons. Answers the column the
// leftmost starts at.
right_draw :: proc(figbar: ^Figbar, colors: [16]u32, end: i32) -> i32 {
    app := &figbar.app
    unread := 0
    for topic, payload in figbar.source.facts {
        if strings.has_prefix(topic, "notif/") && kipp.value(payload, "read") != "1" {
            unread += 1
        }
    }
    // [!] while something is unread, [N] once it has all been read
    mark := unread > 0 ? " [!] " : " [N] "
    column := end - ui.text_width(nil, mark)
    pressed, _ := piece(app, "mark", column, mark, unread > 0 ? colors[ATTENTION] : colors[DIM], colors[BAR])
    // (hole bar-notifications :tags bar) no notifications popup; a left click on the mark should start it, top right.
    _ = pressed

    items := make([dynamic]string, context.temp_allocator)
    for topic, payload in figbar.source.facts {
        if strings.has_prefix(topic, "tray/") && kipp.value(payload, "state") == "registered" {
            append(&items, topic)
        }
    }
    slice.sort(items[:])
    #reverse for topic in items {
        column -= ui.ICON_COLUMNS + 1
        tray_item_draw(figbar, topic, column, colors)
    }
    return column
}

// One tray icon, two cells at column: its pixmap, else its icon name. Left click activates, middle
// is secondary, right asks for the menu.
tray_item_draw :: proc(figbar: ^Figbar, topic: string, column: i32, colors: [16]u32) {
    app := &figbar.app
    payload := figbar.source.facts[topic]
    rect := mu.Rect{column, 0, ui.ICON_COLUMNS, 1}
    pixmap, name := kipp.value(payload, "pixmap"), kipp.value(payload, "icon")
    // (hole tray-icon-path :tags bar :sev polish) icon_path= is not looked in; libicons takes no folder of its own.
    switch {
    case pixmap != "": ui.icon(app, ui.Icon_Path(pixmap), rect, colors[BAR])
    case name != "":   ui.icon(app, ui.Icon_Name(name), rect, colors[BAR])
    case:              mu.draw_text(app.ctx, nil, "?", {column, 0}, ui.color(colors[DIM]))
    }
    id := mu.get_id(app.ctx, topic)
    mu.update_control(app.ctx, id, rect)
    if app.ctx.hover_id != id {
        return
    }
    item := topic[len("tray/"):]
    pressed := app.ctx.mouse_pressed_bits
    // (hole bar-tray-menu :tags bar) no tray menu popup; a right click, or a left one on an is_menu=1 item, should start it under the icon, from the tray/<item>/menu/* facts. ContextMenu stands in.
    menu := .RIGHT in pressed || (.LEFT in pressed && kipp.value(payload, "is_menu") == "1")
    switch {
    case menu:                   source_publish(&figbar.source, "tray/request", "action=menu", fmt.tprintf("item=%s", item))
    case .LEFT in pressed:       source_publish(&figbar.source, "tray/request", "action=activate", fmt.tprintf("item=%s", item))
    case .MIDDLE in pressed:     source_publish(&figbar.source, "tray/request", "action=secondary", fmt.tprintf("item=%s", item))
    }
}

// (hole bar-monitors :tags bar :sev gap) one bar, on the output the compositor picks; each monitor should have its own, and sc2's placement cannot name an output yet.
