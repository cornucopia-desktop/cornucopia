// currant: cornucopia's status bar. One row on the top edge, laid out by currant.conf in seven slots of
// pieces: the built-in ones (tags, date, tray, mark, weather, battery, nightlight, stayawake) and cornucopia's actions. Facts come from
// kippsrv.
//
//     currant [SOCKET]    kippsrv's socket; $XDG_RUNTIME_DIR/kippsrv.sock when none
package bar

import "core:c/libc"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import "core:unicode/utf8"
import kipp "libs:libkipp/src"
import forms "../../../vendor/forms/libforms/src"
import piece "libs:libpiece/src"
import ui "libs:libsc2ui/src"
import "libs:libsc2ui/src/sc2"
import mu "../../../vendor/microui"

// A key the user's currant.conf leaves out takes this file's value.
BUILT_IN :: #load("../currant.conf", cstring)
TAG_COUNT :: 9
NAME_LIMIT :: 15  // the kernel keeps a process name's first 15 bytes

// base16 roles, as libsc2ui's colors_from_palette names them
BACKGROUND :: 0x0
BAR :: 0x1
SELECTION :: 0x2
DIM :: 0x4
TEXT :: 0x5
ATTENTION :: 0x8
ACCENT :: 0xD

Slot :: enum {
    LEFT,
    OUTER_LEFT,
    INNER_LEFT,
    CENTRE,
    INNER_RIGHT,
    OUTER_RIGHT,
    RIGHT,
}

SLOT_NAMES := [Slot]cstring {
    .LEFT        = "left",
    .OUTER_LEFT  = "outer-left",
    .INNER_LEFT  = "inner-left",
    .CENTRE      = "centre",
    .INNER_RIGHT = "inner-right",
    .OUTER_RIGHT = "outer-right",
    .RIGHT       = "right",
}

Builtin :: enum {
    TAGS,
    DATE,
    TRAY,
    MARK,
    WEATHER,
    BATTERY,
    NIGHTLIGHT,
    STAYAWAKE,
}

BUILTIN_NAMES := [Builtin]string {
    .TAGS = "tags",
    .DATE = "date",
    .TRAY = "tray",
    .MARK = "mark",
    .WEATHER = "weather",
    .BATTERY = "battery",
    .NIGHTLIGHT = "nightlight",
    .STAYAWAKE = "stayawake",
}

// One of cornucopia's actions (actions.conf): a shell command with a name.
Action :: struct {
    name, glyph, run, running: string,
}

Piece :: union {
    Builtin,
    Action,
}

Tag_Show :: enum {
    USED,
    ALL,
}

TAG_SHOW_NAMES := [Tag_Show]string {
    .USED = "used",
    .ALL  = "all",
}

Tag_Label :: enum {
    NUMBER,
    ICONS,
    BOTH,
}

TAG_LABEL_NAMES := [Tag_Label]string {
    .NUMBER = "number",
    .ICONS  = "icons",
    .BOTH   = "both",
}

Settings :: struct {
    slots:       [Slot][]Piece,
    fill:        string,
    tag_show:    Tag_Show,
    tag_label:   Tag_Label,
    date_format: cstring,
    seconds:     bool,            // :format shows seconds, so the date changes within a minute
    mark_unread: string,
    mark_read:   string,
    date_run:    string,          // each :run, a shell command; empty for figer's home
    mark_run:    string,
    weather_run: string,
    battery_run: string,
}

Bar :: struct {
    using app: ui.App,
    source:    kipp.Facts,
    built_in:  ^forms.File,
    settings:  Settings,
    arena:     virtual.Arena,     // the settings' strings, freed at each load
    lit:       map[string]bool,   // each action's :running, true while one by that name runs
    checked:   i64,               // the unix second /proc was last read in
    clock:     linux.Fd,          // a timerfd, due when the date or a lit action can next change
    taken:     [dynamic]mu.Rect,  // the pieces drawn this tick, which later ones may not cover
    // read once each tick
    tags:      [TAG_COUNT + 1]Tag,
    tray:      []string,          // the registered items' topics
    unread:    int,
    date:      string,
    tag_label: Tag_Label,         // this tick's: :label, or numbers when that does not fit
}

SUBSCRIPTIONS :: [?]string{"tag/*", "client/*", "focus", "notif/*", "tray/*", "weather/now", "battery", "nightlight", "stayawake"}

Tag :: struct {
    shown_here, shown_elsewhere, occupied, urgent: bool,  // here is the focused monitor
    apps:  []string,                                       // app ids of its windows, in tab order
}

VERSION :: #config(VERSION, 0)  // VERSION's two digits, from build.sh
#assert(VERSION > 0, "build with -define:VERSION=NN, as build.sh does")
NOTICES :: #load("../../build/NOTICES", cstring)  // tools/notices.sh writes it
README :: #load("../../README.md", cstring)

main :: proc() {
    piece.information_flags("currant", VERSION, NOTICES, README)
    path := len(os.args) > 1 ? os.args[1] : fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    bar := Bar {
        app = {
            app_id  = "currant",
            config_path = "currant/currant.conf",
            surface = {kind = sc2.SURFACE_PANEL, position = sc2.POSITION_TOP, rows = 1},
            frame   = frame,
            config  = config,
            config_built_in = string(BUILT_IN),
        },
        built_in = forms.read_text("the built-in currant.conf", BUILT_IN),
        lit      = make(map[string]bool),
    }
    subscriptions := SUBSCRIPTIONS
    kipp.facts_open(&bar.source, path, "currant", subscriptions[:])
    ui.reader_start(&bar.source, kipp.facts_wait)
    bar.clock, _ = linux.timerfd_create(.REALTIME, {.CLOEXEC})
    ui.reader_start(&bar.clock, clock_wait)
    os.exit(ui.run(&bar))
}

// TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET; core:sys/linux names only the first
CLOCK_FLAGS := transmute(linux.ITimer_Flags)u32(0b11)

// Sets the clock to the next second while the date or a lit action needs it, else to the next minute.
clock_set :: proc(bar: ^Bar, now: i64) {
    step := i64(bar.settings.seconds || len(bar.lit) > 0 ? 1 : 60)
    due := linux.ITimer_Spec{value = {time_sec = uint(now - now % step + step)}}
    linux.timerfd_settime(bar.clock, CLOCK_FLAGS, &due, nil)
}

// On a reader thread: wakes the bar when the clock is due, or when the system's time is set.
clock_wait :: proc(clock: ^linux.Fd) -> bool {
    expirations: u64
    _, error := linux.read(clock^, ([^]u8)(&expirations)[:size_of(expirations)])
    return error == .NONE || error == .ECANCELED || error == .EINTR
}

// ---------------------------------------------------------------- config

config :: proc(app: ^ui.App, file: ^forms.File) {
    bar := (^Bar)(app)
    clear(&bar.lit)  // its names are in the arena
    bar.checked = {}
    free_all(virtual.arena_allocator(&bar.arena))
    context.allocator = virtual.arena_allocator(&bar.arena)
    settings := &bar.settings
    for slot in Slot {
        settings.slots[slot] = pieces_read(bar, file, setting(bar, file, "bar", SLOT_NAMES[slot]))
    }
    settings.fill = setting_text(bar, file, "bar", "fill")
    settings.tag_show = choice_read(setting_text(bar, file, "tags", "show"), TAG_SHOW_NAMES)
    settings.tag_label = choice_read(setting_text(bar, file, "tags", "label"), TAG_LABEL_NAMES)
    settings.date_format = strings.clone_to_cstring(setting_text(bar, file, "date", "format"))
    settings.seconds = date_text(settings.date_format, 0) != date_text(settings.date_format, 1)
    settings.mark_unread = setting_text(bar, file, "mark", "unread")
    settings.mark_read = setting_text(bar, file, "mark", "read")
    settings.date_run = setting_text(bar, file, "date", "run")
    settings.mark_run = setting_text(bar, file, "mark", "run")
    settings.weather_run = setting_text(bar, file, "weather", "run")
    settings.battery_run = setting_text(bar, file, "battery", "run")
}

// :key's value in the first form of kind that has it: the user's file first, then the built-in one.
setting :: proc(bar: ^Bar, file: ^forms.File, kind, key: cstring) -> ^forms.Value {
    for source in ([]^forms.File{file, bar.built_in}) {
        for &form in forms.items(forms.all(source)) {
            if forms.kind(&form) != kind {
                continue
            }
            if value := forms.field(source, &form, key); value != nil {
                return value
            }
        }
    }
    return nil
}

setting_text :: proc(bar: ^Bar, file: ^forms.File, kind, key: cstring) -> string {
    value := setting(bar, file, kind, key)
    return value != nil && value.type != forms.LIST ? strings.clone(string(value.text)) : ""
}

choice_read :: proc(word: string, names: [$T]string) -> T {
    for name, choice in names {
        if name == word {
            return choice
        }
    }
    fmt.eprintfln("currant: no such choice %s; %s", word, names[T(0)])
    return T(0)
}

// A slot's list of names, each a built-in piece or an action.
pieces_read :: proc(bar: ^Bar, file: ^forms.File, list: ^forms.Value) -> []Piece {
    pieces := make([dynamic]Piece)
    if list == nil {
        return pieces[:]
    }
    names: for &item in forms.items(list) {
        name := string(item.text)
        for builtin_name, builtin in BUILTIN_NAMES {
            if name == builtin_name {
                append(&pieces, builtin)
                continue names
            }
        }
        if action, found := action_find(bar, file, name); found {
            append(&pieces, action)
            if action.running != "" {
                bar.lit[action.running] = false
            }
            continue
        }
        fmt.eprintfln("currant: no piece or action named %s", name)
    }
    return pieces[:]
}

// The first (action :name NAME) form: the user's file first, then the built-in one.
action_find :: proc(bar: ^Bar, file: ^forms.File, name: string) -> (action: Action, found: bool) {
    for source in ([]^forms.File{file, bar.built_in}) {
        for &form in forms.items(forms.all(source)) {
            if forms.kind(&form) != "action" || string(forms.field_text(source, &form, "name")) != name {
                continue
            }
            text :: proc(source: ^forms.File, form: ^forms.Value, key: cstring) -> string {
                return strings.clone(string(forms.field_text(source, form, key)))
            }
            action = {text(source, &form, "name"), text(source, &form, "glyph"), text(source, &form, "run"), text(source, &form, "running")}
            return action, true
        }
    }
    return {}, false
}

// ---------------------------------------------------------------- layout

frame :: proc(app: ^ui.App) {
    bar := (^Bar)(app)
    kipp.facts_take(&bar.source)
    now := time.to_unix_seconds(time.now())  // not libc.time, whose coarse clock can lag a due timer
    clock_set(bar, now)
    processes_check(bar, now)
    bar.tags = tags_read(bar.source.facts)
    bar.tray = tray_items(bar.source.facts)
    bar.unread = unread_count(bar.source.facts)
    bar.date = date_text(bar.settings.date_format, now)
    bar.tag_label = bar.settings.tag_label
    clear(&bar.taken)
    columns := i32(app.screen.columns)
    mu.draw_rect(app.ctx, {0, 0, columns, 1}, ui.color(ui.palette(app)[BAR]))
    fill(bar, columns)

    // The centre and the quarter points are fixed; the rest hang off them or the edges. A piece
    // that would cover one drawn before it is left out, with the rest of its run past it.
    centre := run_width(bar, .CENTRE)
    centre_start := (columns - centre) / 2
    run_draw(bar, .CENTRE, centre_start, +1)
    run_draw(bar, .INNER_LEFT, centre_start - 1, -1)
    run_draw(bar, .INNER_RIGHT, centre_start + centre + 1, +1)
    run_draw(bar, .OUTER_LEFT, columns / 4 - run_width(bar, .OUTER_LEFT) / 2, +1)
    run_draw(bar, .OUTER_RIGHT, columns * 3 / 4 - run_width(bar, .OUTER_RIGHT) / 2, +1)
    run_draw(bar, .LEFT, 1, +1)
    run_draw(bar, .RIGHT, columns - 1, -1)
}

// The fill glyph across the bar; pieces clear the cells they and their neighbours need.
fill :: proc(bar: ^Bar, columns: i32) {
    if bar.settings.fill == "" {
        return
    }
    count := max(columns - 2, 0) / max(ui.text_width(nil, bar.settings.fill), 1)
    run := strings.repeat(bar.settings.fill, int(count), context.temp_allocator)
    mu.draw_text(bar.ctx, nil, run, {1, 0}, ui.color(ui.palette(bar)[DIM]))
}

// Its pieces with a blank cell between each two. A piece with nothing to show takes no cells.
run_width :: proc(bar: ^Bar, slot: Slot) -> (width: i32) {
    for piece in bar.settings.slots[slot] {
        own := piece_width(bar, piece)
        width += own + (own > 0 && width > 0 ? 1 : 0)
    }
    return
}

// A slot's pieces from column, a blank cell apart: rightward for +1, leftward (ending there) for
// -1. Tags that do not fit with their icons try again as numbers.
run_draw :: proc(bar: ^Bar, slot: Slot, column: i32, direction: i32) {
    pieces := bar.settings.slots[slot]
    column := column
    for index in 0 ..< len(pieces) {
        piece := pieces[direction > 0 ? index : len(pieces) - 1 - index]
        rect := piece_rect(bar, piece, column, direction)
        if rect.w == 0 {
            continue
        }
        if builtin, is_builtin := piece.(Builtin); is_builtin && builtin == .TAGS && !fits(bar, rect) {
            bar.tag_label = .NUMBER
            rect = piece_rect(bar, piece, column, direction)
        }
        if !fits(bar, rect) {
            return
        }
        start, width := rect.x, rect.w
        // one blank cell either side, so the fill never touches a piece
        for blank in ([]i32{start - 1, start + width}) {
            if !covers(bar, {blank, 0, 1, 1}) {
                mu.draw_rect(bar.ctx, {blank, 0, 1, 1}, ui.color(ui.palette(bar)[BAR]))
            }
        }
        piece_draw(bar, piece, start)
        append(&bar.taken, rect)
        column += direction * (width + 1)
    }
}

piece_rect :: proc(bar: ^Bar, piece: Piece, column: i32, direction: i32) -> mu.Rect {
    width := piece_width(bar, piece)
    return {direction > 0 ? column : column - width, 0, width, 1}
}

// Inside the bar's edge cells and over no piece drawn before it.
fits :: proc(bar: ^Bar, rect: mu.Rect) -> bool {
    return rect.x >= 1 && rect.x + rect.w <= i32(bar.screen.columns) - 1 && !covers(bar, rect)
}

covers :: proc(bar: ^Bar, rect: mu.Rect) -> bool {
    for taken in bar.taken {
        if rect.x < taken.x + taken.w && taken.x < rect.x + rect.w {
            return true
        }
    }
    return false
}

piece_width :: proc(bar: ^Bar, piece: Piece) -> i32 {
    switch piece in piece {
    case Builtin:
        switch piece {
        case .TAGS: return tags_width(bar)
        case .DATE: return ui.text_width(nil, bar.date)
        case .TRAY: return 1 + i32(len(bar.tray)) * (ui.ICON_COLUMNS + 1)
        case .MARK: return ui.text_width(nil, mark_text(bar))
        case .WEATHER: return ui.text_width(nil, weather_text(bar))
        case .BATTERY: return ui.text_width(nil, battery_text(bar))
        case .NIGHTLIGHT, .STAYAWAKE: return 2
        }
    case Action:
        return 2
    }
    return 0
}

piece_draw :: proc(bar: ^Bar, piece: Piece, column: i32) {
    colors := ui.palette(bar)
    switch piece in piece {
    case Builtin:
        switch piece {
        case .TAGS: tags_draw(bar, column)
        case .DATE:
            if .LEFT in button(bar, "date", column, bar.date, colors[TEXT], colors[BAR]) {
                click_run(bar.settings.date_run, ":cal")
            }
        case .TRAY: tray_draw(bar, column)
        case .MARK:
            if .LEFT in button(bar, "mark", column, mark_text(bar), bar.unread > 0 ? colors[ATTENTION] : colors[DIM], colors[BAR]) {
                click_run(bar.settings.mark_run, ":notif")
            }
        case .WEATHER:
            _, known := bar.source.facts["weather/now"]
            if .LEFT in button(bar, "weather", column, weather_text(bar), known ? colors[TEXT] : colors[DIM], colors[BAR]) {
                click_run(bar.settings.weather_run, ":weather")
            }
        case .BATTERY:
            if .LEFT in button(bar, "battery", column, battery_text(bar), battery_low(bar) ? colors[ATTENTION] : colors[TEXT], colors[BAR]) {
                click_run(bar.settings.battery_run, ":power")
            }
        case .NIGHTLIGHT: switch_draw(bar, column, '\U000f050e', "nightlight")
        case .STAYAWAKE:  switch_draw(bar, column, '\U000f0176', "stayawake")
        }
    case Action:
        glyph, _ := utf8.decode_rune_in_string(piece.glyph)
        mu.layout_set_next(bar.ctx, {column, 0, 2, 1}, false)
        if .SUBMIT in ui.glyph_button(bar, glyph, lit = bar.lit[piece.running] or_else false) {
            ui.shell_detach(piece.run)
        }
    }
}

// A button for one of oranger's on and off facts, lit while it is on.
switch_draw :: proc(bar: ^Bar, column: i32, glyph: rune, fact: string) {
    mu.layout_set_next(bar.ctx, {column, 0, 2, 1}, false)
    lit := kipp.value(bar.source.facts[fact] or_else "", "state") == "on"
    if .SUBMIT in ui.glyph_button(bar, glyph, lit = lit) {
        kipp.facts_publish(&bar.source, fmt.tprintf("oranger/%s", fact), "action=toggle")
    }
}

// Text on a button at column; the mouse buttons pressed on it this tick.
button :: proc(bar: ^Bar, name: string, column: i32, text: string, ink, background: u32) -> (pressed: mu.Mouse_Set) {
    rect := mu.Rect{column, 0, ui.text_width(nil, text), 1}
    ui.button_draw(bar, rect, background, ink)
    mu.draw_text(bar.ctx, nil, text, {column, 0}, ui.color(ink))
    return clicked(bar, name, rect)
}

clicked :: proc(bar: ^Bar, name: string, rect: mu.Rect) -> mu.Mouse_Set {
    id := mu.get_id(bar.ctx, name)
    mu.update_control(bar.ctx, id, rect)
    return bar.ctx.hover_id == id ? bar.ctx.mouse_pressed_bits : {}
}

// --------------------------------------- date, mark, weather and battery

// The date and time at a unix second by :format; the day without its leading zero.
date_text :: proc(format: cstring, second: i64) -> string {
    moment := libc.time_t(second)
    buffer: [128]u8
    length := libc.strftime(raw_data(buffer[:]), len(buffer), format, libc.localtime(&moment))
    text := string(buffer[:length])
    // (hole currant-date-zero-strip :tags bar :sev gap) date_text unconditionally strips a '0' at byte index 4 assuming "%a %d ..."; custom :format strings like "%H:%M:%S" get mangled (14:00:00 -> 14:0:00). Use %-d in the default format instead.
    if len(text) > 4 && text[4] == '0' {
        text = strings.concatenate({text[:4], text[5:]}, context.temp_allocator)
    }
    return fmt.tprintf(" %s ", text)
}

unread_count :: proc(facts: map[string]string) -> (unread: int) {
    for topic, payload in facts {
        if strings.has_prefix(topic, "notif/") && kipp.value(payload, "read") != "1" {
            unread += 1
        }
    }
    return
}

mark_text :: proc(bar: ^Bar) -> string {
    return fmt.tprintf(" %s ", bar.unread > 0 ? bar.settings.mark_unread : bar.settings.mark_read)
}

// The sky's glyph and the temperature now; Nerd Font's "not available" glyph before kippsrv has any.
weather_text :: proc(bar: ^Bar) -> string {
    payload, known := bar.source.facts["weather/now"]
    if !known {
        return " \ue374 "
    }
    return fmt.tprintf(" %s %s°%s ", kipp.value(payload, "glyph"), kipp.value(payload, "temp"), kipp.value(payload, "degrees"))
}

BATTERY_LOW :: 15  // percent

// A glyph and the percent; empty on a machine with no battery, which has no battery fact.
battery_text :: proc(bar: ^Bar) -> string {
    payload, known := bar.source.facts["battery"]
    if !known {
        return ""
    }
    glyph := battery_discharging(payload) ? '\U000f0079' : '\U000f0084'
    return fmt.tprintf(" %c %s%% ", glyph, kipp.value(payload, "percent"))
}

battery_low :: proc(bar: ^Bar) -> bool {
    payload := bar.source.facts["battery"] or_else ""
    percent, _ := strconv.parse_int(kipp.value(payload, "percent"))
    return battery_discharging(payload) && percent <= BATTERY_LOW
}

battery_discharging :: proc(payload: string) -> bool {
    return kipp.value(payload, "state") == "discharging"
}

// --------------------------------------------------------------- actions

// (hole currant-proc-poll :tags (bar perf post-release-feature) :sev polish) processes_check crawls every /proc/<pid>/comm once a second to light :running actions and truncates names at 15 bytes; tracking spawned PIDs or reporting state over kipp avoids polling /proc.
// Once a second: which of the actions' :running names have a process. A name is matched on the
// 15 bytes the kernel keeps of it.
processes_check :: proc(bar: ^Bar, now: i64) {
    if len(bar.lit) == 0 || now == bar.checked {
        return
    }
    bar.checked = now
    for name in bar.lit {
        bar.lit[name] = false
    }
    entries, error := os.read_all_directory_by_path("/proc", context.temp_allocator)
    if error != nil {
        return
    }
    unlit := len(bar.lit)
    for entry in entries {
        if unlit == 0 {
            return
        }
        if entry.name[0] < '0' || entry.name[0] > '9' {
            continue
        }
        comm, _ := os.read_entire_file_from_path(fmt.tprintf("/proc/%s/comm", entry.name), context.temp_allocator)
        process := strings.trim_right(string(comm), "\n")
        for name, lit in bar.lit {
            if !lit && name[:min(len(name), NAME_LIMIT)] == process {
                bar.lit[name] = true
                unlit -= 1
            }
        }
    }
}

// ------------------------------------------------------------------ tags

// Tags are shared by every monitor (ws.md decision 1), so one run shows them all: each from its
// tag/<monitor>/<n> facts, shown_here when it is on the monitor that has the focus, and its apps
// from the client/<n> facts.
tags_read :: proc(facts: map[string]string) -> (tags: [TAG_COUNT + 1]Tag) {
    focused := kipp.value(facts["focus"] or_else "", "mon")
    Window :: struct {
        tag:      int,
        monitor:  string,
        position: int,
        app:      string,
    }
    windows := make([dynamic]Window, context.temp_allocator)
    for topic, payload in facts {
        switch {
        case strings.has_prefix(topic, "client/"):
            tag, _ := strconv.parse_int(kipp.value(payload, "tag"))
            position, _ := strconv.parse_int(kipp.value(payload, "position"))
            append(&windows, Window{tag, kipp.value(payload, "monitor"), position, kipp.value(payload, "app")})
        case strings.has_prefix(topic, "tag/"):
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
    }
    slice.sort_by(windows[:], proc(first, second: Window) -> bool {
        return first.monitor != second.monitor ? first.monitor < second.monitor : first.position < second.position
    })
    for number in 1 ..= TAG_COUNT {
        apps := make([dynamic]string, context.temp_allocator)
        for window in windows {
            if window.tag == number {
                append(&apps, window.app)
            }
        }
        tags[number].apps = apps[:]
    }
    return
}

tag_shown :: proc(bar: ^Bar, tag: Tag) -> bool {
    return bar.settings.tag_show == .ALL || tag.occupied || tag.shown_here || tag.shown_elsewhere
}

// " 1 ", " ▢▢ " or " 1 ▢▢ "; a tag with no windows shows its number either way.
tag_width :: proc(bar: ^Bar, number: int) -> i32 {
    apps := i32(len(bar.tags[number].apps))
    if bar.tag_label == .NUMBER || apps == 0 {
        return 3
    }
    icons := apps * ui.ICON_COLUMNS + 1
    return bar.tag_label == .ICONS ? 1 + icons : 3 + icons
}

tags_width :: proc(bar: ^Bar) -> (width: i32) {
    for number in 1 ..= TAG_COUNT {
        if tag_shown(bar, bar.tags[number]) {
            width += tag_width(bar, number)
        }
    }
    return
}

// Each shown tag from column; a click shows one.
tags_draw :: proc(bar: ^Bar, column: i32) {
    colors := ui.palette(bar)
    column := column
    for number in 1 ..= TAG_COUNT {
        tag := bar.tags[number]
        if !tag_shown(bar, tag) {
            continue
        }
        ink, background := colors[DIM], colors[BAR]
        switch {
        case tag.urgent:          ink, background = colors[BACKGROUND], colors[ATTENTION]
        case tag.shown_here:      ink, background = colors[BACKGROUND], colors[ACCENT]
        case tag.shown_elsewhere: ink, background = colors[TEXT], colors[SELECTION]
        case tag.occupied:        ink = colors[TEXT]
        }
        width := tag_width(bar, number)
        rect := mu.Rect{column, 0, width, 1}
        ui.button_draw(bar, rect, background, ink)
        icons_at := column + 1
        if bar.tag_label != .ICONS || len(tag.apps) == 0 {
            mu.draw_text(bar.ctx, nil, fmt.tprintf("%d", number), {column + 1, 0}, ui.color(ink))
            icons_at += 2
        }
        if bar.tag_label != .NUMBER {
            for app, index in tag.apps {
                at := icons_at + i32(index) * ui.ICON_COLUMNS
                ui.icon(bar, ui.Icon_App(app), {at, 0, ui.ICON_COLUMNS, 1}, 0)
            }
        }
        // (hole neutral-requests :tags (bar post-release-feature) :sev polish) the bar's requests are named after oranger (oranger/tag, oranger/nightlight, and brightness-cornucopia.lua's oranger/dim), so another WM's kippsrv adapter must take oranger/*; they become tag/request, nightlight/request and dim/request, which oranger's socket takes too, and a --topics flag prints every topic the bar reads and sends, for adapter writers.
        if .LEFT in clicked(bar, fmt.tprintf("tag %d", number), rect) {
            kipp.facts_publish(&bar.source, "oranger/tag", fmt.tprintf("tag=%d", number))
        }
        column += width
    }
}

// ------------------------------------------------------------------ tray

tray_items :: proc(facts: map[string]string) -> []string {
    items := make([dynamic]string, context.temp_allocator)
    for topic, payload in facts {
        if strings.has_prefix(topic, "tray/") && kipp.value(payload, "state") == "registered" {
            append(&items, topic)
        }
    }
    slice.sort(items[:])
    return items[:]
}

tray_draw :: proc(bar: ^Bar, column: i32) {
    for topic, index in bar.tray {
        tray_item_draw(bar, topic, column + 1 + i32(index) * (ui.ICON_COLUMNS + 1))
    }
}

// One tray icon at column: its pixmap, else its icon name. Left click activates, middle is
// secondary, right asks for the menu.
tray_item_draw :: proc(bar: ^Bar, topic: string, column: i32) {
    colors := ui.palette(bar)
    payload := bar.source.facts[topic]
    rect := mu.Rect{column, 0, ui.ICON_COLUMNS, 1}
    pixmap, name, folder := kipp.value(payload, "pixmap"), kipp.value(payload, "icon"), kipp.value(payload, "icon_path")
    switch {
    case pixmap != "":               ui.icon(bar, ui.Icon_Path(pixmap), rect, colors[BAR])
    case name != "" && folder != "": ui.icon(bar, ui.Icon_Name_In{folder, name}, rect, colors[BAR])
    case name != "":                 ui.icon(bar, ui.Icon_Name(name), rect, colors[BAR])
    case:              mu.draw_text(bar.ctx, nil, "?", {column, 0}, ui.color(colors[DIM]))
    }
    pressed := clicked(bar, topic, rect)
    item := topic[len("tray/"):]
    menu := .RIGHT in pressed || (.LEFT in pressed && kipp.value(payload, "is_menu") == "1")
    switch {
    case menu && has_menu(bar, topic): figer_run(":tray", item)
    // the few applications that draw their own menu
    case menu:               kipp.facts_publish(&bar.source, "tray/request", "action=menu", fmt.tprintf("item=%s", item))
    case .LEFT in pressed:   kipp.facts_publish(&bar.source, "tray/request", "action=activate", fmt.tprintf("item=%s", item))
    case .MIDDLE in pressed: kipp.facts_publish(&bar.source, "tray/request", "action=secondary", fmt.tprintf("item=%s", item))
    }
}

has_menu :: proc(bar: ^Bar, topic: string) -> bool {
    entries := fmt.tprintf("%s/menu/", topic)
    for fact in bar.source.facts {
        if strings.has_prefix(fact, entries) {
            return true
        }
    }
    return false
}

// ----------------------------------------------------------------- figer

// A built-in piece's click: its :run, or figer on home when it has none.
click_run :: proc(run, home: string) {
    if run != "" {
        ui.shell_detach(run)
    } else {
        figer_run(home)
    }
}

// Runs figer on the home these arguments name, as an action runs; a running figer takes it.
figer_run :: proc(home: string, argument: ..string) {
    arguments := make([dynamic]string, context.temp_allocator)
    append(&arguments, "sc2", "figer", home)
    append(&arguments, ..argument)
    ui.program_detach(arguments[:])
}

// (hole bar-monitors :tags (bar post-release-feature) :sev gap) one bar, on the output the compositor picks; each monitor should have its own, and sc2's placement cannot name an output yet.
