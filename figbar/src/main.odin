// figbar: fig's status bar. One row on the top edge, laid out by figbar.conf in seven slots of
// pieces: the built-in ones (tags, date, tray, mark, weather, nightlight) and fig's actions. Facts come from
// kippsrv.
//
//     figbar [SOCKET]    kippsrv's socket; $XDG_RUNTIME_DIR/kippsrv.sock when none
package figbar

import "core:c/libc"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import kipp "figlibs:libkipp/src"
import forms "figlibs:libforms/src"
import ui "figlibs:libsc2ui/src"
import "figlibs:libsc2ui/src/sc2"
import mu "../../vendor/microui"

// A key the user's figbar.conf leaves out takes this file's value.
BUILT_IN :: #load("figbar.conf", string)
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
    NIGHTLIGHT,
}

BUILTIN_NAMES := [Builtin]string {
    .TAGS = "tags",
    .DATE = "date",
    .TRAY = "tray",
    .MARK = "mark",
    .WEATHER = "weather",
    .NIGHTLIGHT = "nightlight",
}

// One of fig's actions (actions.conf): a shell command with a name.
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
    mark_unread: string,
    mark_read:   string,
}

Figbar :: struct {
    using app: ui.App,
    source:    Source,
    built_in:  ^forms.File,
    settings:  Settings,
    arena:     virtual.Arena,     // the settings' strings, freed at each load
    lit:       map[string]bool,   // each action's :running, true while one by that name runs
    checked:   i64,               // the unix second /proc was last read in
    taken:     [dynamic]mu.Rect,  // the pieces drawn this tick, which later ones may not cover
    tags:      [TAG_COUNT + 1]Tag,
    tag_label: Tag_Label,         // this tick's: :label, or numbers when that does not fit
    popup:     Maybe(Popup),      // the one popup open
    toggled:   bool,              // a piece opened or closed it this tick
}

// A popup the bar started, by the arguments it was started with.
Popup :: struct {
    arguments: string,
    process:   posix.pid_t,
}

Tag :: struct {
    shown_here, shown_elsewhere, occupied, urgent: bool,  // here is the focused monitor
    apps:  []string,                                       // app ids of its windows, in tab order
}

main :: proc() {
    path := len(os.args) > 1 ? os.args[1] : fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    figbar := Figbar {
        app = {
            app_id  = "figbar",
            config_path = "figbar/figbar.conf",
            surface = {kind = sc2.SURFACE_PANEL, position = sc2.POSITION_TOP, rows = 1},
            frame   = frame,
            config  = config,
            config_built_in = BUILT_IN,
        },
        built_in = forms.read_text("the built-in figbar.conf", strings.clone_to_cstring(BUILT_IN)),
        lit      = make(map[string]bool),
    }
    source_open(&figbar.source, path)
    ui.reader_start(&figbar, second_wait)
    os.exit(ui.run(&figbar))
}

// On a reader thread: wakes the bar at each new second, for the clock and the lit actions.
second_wait :: proc(figbar: ^Figbar) -> bool {
    second := i64(time.Second)
    time.sleep(time.Duration(second - time.to_unix_nanoseconds(time.now()) % second))
    return true
}

// ---------------------------------------------------------------- config

config :: proc(app: ^ui.App, file: ^forms.File) {
    figbar := (^Figbar)(app)
    clear(&figbar.lit)  // its names are in the arena
    figbar.checked = {}
    free_all(virtual.arena_allocator(&figbar.arena))
    context.allocator = virtual.arena_allocator(&figbar.arena)
    settings := &figbar.settings
    for slot in Slot {
        settings.slots[slot] = pieces_read(figbar, file, setting(figbar, file, "bar", SLOT_NAMES[slot]))
    }
    settings.fill = setting_text(figbar, file, "bar", "fill")
    settings.tag_show = choice_read(setting_text(figbar, file, "tags", "show"), TAG_SHOW_NAMES)
    settings.tag_label = choice_read(setting_text(figbar, file, "tags", "label"), TAG_LABEL_NAMES)
    settings.date_format = strings.clone_to_cstring(setting_text(figbar, file, "date", "format"))
    settings.mark_unread = setting_text(figbar, file, "mark", "unread")
    settings.mark_read = setting_text(figbar, file, "mark", "read")
}

// :key's value in the first form of kind that has it: the user's file first, then the built-in one.
setting :: proc(figbar: ^Figbar, file: ^forms.File, kind, key: cstring) -> ^forms.Value {
    for source in ([]^forms.File{file, figbar.built_in}) {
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

setting_text :: proc(figbar: ^Figbar, file: ^forms.File, kind, key: cstring) -> string {
    value := setting(figbar, file, kind, key)
    return value != nil && value.type != forms.LIST ? strings.clone(string(value.text)) : ""
}

choice_read :: proc(word: string, names: [$T]string) -> T {
    for name, choice in names {
        if name == word {
            return choice
        }
    }
    fmt.eprintfln("figbar: no such choice %s; %s", word, names[T(0)])
    return T(0)
}

// A slot's list of names, each a built-in piece or an action.
pieces_read :: proc(figbar: ^Figbar, file: ^forms.File, list: ^forms.Value) -> []Piece {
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
        if action, found := action_find(figbar, file, name); found {
            append(&pieces, action)
            if action.running != "" {
                figbar.lit[action.running] = false
            }
            continue
        }
        fmt.eprintfln("figbar: no piece or action named %s", name)
    }
    return pieces[:]
}

// The first (action :name NAME) form: the user's file first, then the built-in one.
action_find :: proc(figbar: ^Figbar, file: ^forms.File, name: string) -> (action: Action, found: bool) {
    for source in ([]^forms.File{file, figbar.built_in}) {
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
    figbar := (^Figbar)(app)
    source_take(&figbar.source)
    processes_check(figbar)
    popup_reap(figbar)
    figbar.tags = tags_read(figbar.source.facts)
    figbar.tag_label = figbar.settings.tag_label
    clear(&figbar.taken)
    columns := i32(app.screen.columns)
    mu.draw_rect(app.ctx, {0, 0, columns, 1}, ui.color(ui.palette(app)[BAR]))
    fill(figbar, columns)

    // The centre and the quarter points are fixed; the rest hang off them or the edges. A piece
    // that would cover one drawn before it is left out, with the rest of its run past it.
    centre := run_width(figbar, .CENTRE)
    centre_start := (columns - centre) / 2
    run_draw(figbar, .CENTRE, centre_start, +1)
    run_draw(figbar, .INNER_LEFT, centre_start - 1, -1)
    run_draw(figbar, .INNER_RIGHT, centre_start + centre + 1, +1)
    run_draw(figbar, .OUTER_LEFT, columns / 4 - run_width(figbar, .OUTER_LEFT) / 2, +1)
    run_draw(figbar, .OUTER_RIGHT, columns * 3 / 4 - run_width(figbar, .OUTER_RIGHT) / 2, +1)
    run_draw(figbar, .LEFT, 1, +1)
    run_draw(figbar, .RIGHT, columns - 1, -1)

    // the compositor leaves a press on the bar to the bar, so the bar closes its own popup
    if app.ctx.mouse_pressed_bits != {} && !figbar.toggled {
        popup_close(figbar)
    }
    figbar.toggled = false
}

// The fill glyph across the bar; pieces clear the cells they and their neighbours need.
fill :: proc(figbar: ^Figbar, columns: i32) {
    if figbar.settings.fill == "" {
        return
    }
    ink := ui.color(ui.palette(figbar)[DIM])
    for column in 1 ..< columns - 1 {
        mu.draw_text(figbar.ctx, nil, figbar.settings.fill, {column, 0}, ink)
    }
}

// Its pieces with a blank cell between each two.
run_width :: proc(figbar: ^Figbar, slot: Slot) -> (width: i32) {
    for piece, index in figbar.settings.slots[slot] {
        width += piece_width(figbar, piece) + (index > 0 ? 1 : 0)
    }
    return
}

// A slot's pieces from column, a blank cell apart: rightward for +1, leftward (ending there) for
// -1. Tags that do not fit with their icons try again as numbers.
run_draw :: proc(figbar: ^Figbar, slot: Slot, column: i32, direction: i32) {
    pieces := figbar.settings.slots[slot]
    column := column
    for index in 0 ..< len(pieces) {
        piece := pieces[direction > 0 ? index : len(pieces) - 1 - index]
        rect := piece_rect(figbar, piece, column, direction)
        if builtin, is_builtin := piece.(Builtin); is_builtin && builtin == .TAGS && !fits(figbar, rect) {
            figbar.tag_label = .NUMBER
            rect = piece_rect(figbar, piece, column, direction)
        }
        if !fits(figbar, rect) {
            return
        }
        start, width := rect.x, rect.w
        // one blank cell either side, so the fill never touches a piece
        for blank in ([]i32{start - 1, start + width}) {
            if !covers(figbar, {blank, 0, 1, 1}) {
                mu.draw_rect(figbar.ctx, {blank, 0, 1, 1}, ui.color(ui.palette(figbar)[BAR]))
            }
        }
        piece_draw(figbar, piece, start)
        append(&figbar.taken, rect)
        column += direction * (width + 1)
    }
}

piece_rect :: proc(figbar: ^Figbar, piece: Piece, column: i32, direction: i32) -> mu.Rect {
    width := piece_width(figbar, piece)
    return {direction > 0 ? column : column - width, 0, width, 1}
}

// Inside the bar's edge cells and over no piece drawn before it.
fits :: proc(figbar: ^Figbar, rect: mu.Rect) -> bool {
    return rect.x >= 1 && rect.x + rect.w <= i32(figbar.screen.columns) - 1 && !covers(figbar, rect)
}

covers :: proc(figbar: ^Figbar, rect: mu.Rect) -> bool {
    for taken in figbar.taken {
        if rect.x < taken.x + taken.w && taken.x < rect.x + rect.w {
            return true
        }
    }
    return false
}

piece_width :: proc(figbar: ^Figbar, piece: Piece) -> i32 {
    switch piece in piece {
    case Builtin:
        switch piece {
        case .TAGS: return tags_width(figbar)
        case .DATE: return ui.text_width(nil, date_text(figbar))
        case .TRAY: return 1 + i32(len(tray_items(figbar))) * (ui.ICON_COLUMNS + 1)
        case .MARK: return ui.text_width(nil, mark_text(figbar))
        case .WEATHER: return ui.text_width(nil, weather_text(figbar))
        case .NIGHTLIGHT: return 2
        }
    case Action:
        return 2
    }
    return 0
}

piece_draw :: proc(figbar: ^Figbar, piece: Piece, column: i32) {
    colors := ui.palette(figbar)
    switch piece in piece {
    case Builtin:
        switch piece {
        case .TAGS: tags_draw(figbar, column)
        case .DATE:
            if .LEFT in button(figbar, "date", column, date_text(figbar), colors[TEXT], colors[BAR]) {
                popup_toggle(figbar, "figbar-calendar")
            }
        case .TRAY: tray_draw(figbar, column)
        case .MARK:
            unread := unread_count(figbar) > 0
            if .LEFT in button(figbar, "mark", column, mark_text(figbar), unread ? colors[ATTENTION] : colors[DIM], colors[BAR]) {
                popup_toggle(figbar, "figbar-notifications")
            }
        case .WEATHER:
            _, known := figbar.source.facts["weather/now"]
            if .LEFT in button(figbar, "weather", column, weather_text(figbar), known ? colors[TEXT] : colors[DIM], colors[BAR]) {
                popup_toggle(figbar, "figbar-weather")
            }
        case .NIGHTLIGHT:
            mu.layout_set_next(figbar.ctx, {column, 0, 2, 1}, false)
            lit := kipp.value(figbar.source.facts["nightlight"] or_else "", "state") == "on"
            if .SUBMIT in ui.glyph_button(figbar, '\U000f050e', lit = lit) {
                source_publish(&figbar.source, "oranger/nightlight", "action=toggle")
            }
        }
    case Action:
        glyph, _ := utf8.decode_rune_in_string(piece.glyph)
        mu.layout_set_next(figbar.ctx, {column, 0, 2, 1}, false)
        if .SUBMIT in ui.glyph_button(figbar, glyph, lit = figbar.lit[piece.running] or_else false) {
            ui.shell_detach(piece.run)
        }
    }
}

// Text on a button at column; the mouse buttons pressed on it this tick.
button :: proc(figbar: ^Figbar, name: string, column: i32, text: string, ink, background: u32) -> (pressed: mu.Mouse_Set) {
    rect := mu.Rect{column, 0, ui.text_width(nil, text), 1}
    ui.button_draw(figbar, rect, background, ink)
    mu.draw_text(figbar.ctx, nil, text, {column, 0}, ui.color(ink))
    return clicked(figbar, name, rect)
}

clicked :: proc(figbar: ^Figbar, name: string, rect: mu.Rect) -> mu.Mouse_Set {
    id := mu.get_id(figbar.ctx, name)
    mu.update_control(figbar.ctx, id, rect)
    return figbar.ctx.hover_id == id ? figbar.ctx.mouse_pressed_bits : {}
}

// ------------------------------------------------ date, mark and weather

// The date and time by :format; the day without its leading zero.
date_text :: proc(figbar: ^Figbar) -> string {
    now := libc.time(nil)
    buffer: [128]u8
    length := libc.strftime(raw_data(buffer[:]), len(buffer), figbar.settings.date_format, libc.localtime(&now))
    text := string(buffer[:length])
    if len(text) > 4 && text[4] == '0' {
        text = strings.concatenate({text[:4], text[5:]}, context.temp_allocator)
    }
    return fmt.tprintf(" %s ", text)
}

unread_count :: proc(figbar: ^Figbar) -> (unread: int) {
    for topic, payload in figbar.source.facts {
        if strings.has_prefix(topic, "notif/") && kipp.value(payload, "read") != "1" {
            unread += 1
        }
    }
    return
}

mark_text :: proc(figbar: ^Figbar) -> string {
    return fmt.tprintf(" %s ", unread_count(figbar) > 0 ? figbar.settings.mark_unread : figbar.settings.mark_read)
}

// The sky's glyph and the temperature now; Nerd Font's "not available" glyph before kippsrv has any.
weather_text :: proc(figbar: ^Figbar) -> string {
    payload, known := figbar.source.facts["weather/now"]
    if !known {
        return " \ue374 "
    }
    return fmt.tprintf(" %s %s°%s ", kipp.value(payload, "glyph"), kipp.value(payload, "temp"), kipp.value(payload, "degrees"))
}

// --------------------------------------------------------------- actions

// Once a second: which of the actions' :running names have a process. A name is matched on the
// 15 bytes the kernel keeps of it.
processes_check :: proc(figbar: ^Figbar) {
    second := time.to_unix_seconds(time.now())
    if len(figbar.lit) == 0 || second == figbar.checked {
        return
    }
    figbar.checked = second
    for name in figbar.lit {
        figbar.lit[name] = false
    }
    entries, error := os.read_all_directory_by_path("/proc", context.temp_allocator)
    if error != nil {
        return
    }
    for entry in entries {
        if entry.name[0] < '0' || entry.name[0] > '9' {
            continue
        }
        comm, _ := os.read_entire_file_from_path(fmt.tprintf("/proc/%s/comm", entry.name), context.temp_allocator)
        process := strings.trim_right(string(comm), "\n")
        for name in figbar.lit {
            if name[:min(len(name), NAME_LIMIT)] == process {
                figbar.lit[name] = true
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

tag_shown :: proc(figbar: ^Figbar, tag: Tag) -> bool {
    return figbar.settings.tag_show == .ALL || tag.occupied || tag.shown_here || tag.shown_elsewhere
}

// " 1 ", " ▢▢ " or " 1 ▢▢ "; a tag with no windows shows its number either way.
tag_width :: proc(figbar: ^Figbar, number: int) -> i32 {
    apps := i32(len(figbar.tags[number].apps))
    if figbar.tag_label == .NUMBER || apps == 0 {
        return 3
    }
    icons := apps * ui.ICON_COLUMNS + 1
    return figbar.tag_label == .ICONS ? 1 + icons : 3 + icons
}

tags_width :: proc(figbar: ^Figbar) -> (width: i32) {
    for number in 1 ..= TAG_COUNT {
        if tag_shown(figbar, figbar.tags[number]) {
            width += tag_width(figbar, number)
        }
    }
    return
}

// Each shown tag from column; a click shows one.
tags_draw :: proc(figbar: ^Figbar, column: i32) {
    colors := ui.palette(figbar)
    column := column
    for number in 1 ..= TAG_COUNT {
        tag := figbar.tags[number]
        if !tag_shown(figbar, tag) {
            continue
        }
        ink, background := colors[DIM], colors[BAR]
        switch {
        case tag.urgent:          ink, background = colors[BACKGROUND], colors[ATTENTION]
        case tag.shown_here:      ink, background = colors[BACKGROUND], colors[ACCENT]
        case tag.shown_elsewhere: ink, background = colors[TEXT], colors[SELECTION]
        case tag.occupied:        ink = colors[TEXT]
        }
        width := tag_width(figbar, number)
        rect := mu.Rect{column, 0, width, 1}
        ui.button_draw(figbar, rect, background, ink)
        icons_at := column + 1
        if figbar.tag_label != .ICONS || len(tag.apps) == 0 {
            mu.draw_text(figbar.ctx, nil, fmt.tprintf("%d", number), {column + 1, 0}, ui.color(ink))
            icons_at += 2
        }
        if figbar.tag_label != .NUMBER {
            for app, index in tag.apps {
                at := icons_at + i32(index) * ui.ICON_COLUMNS
                ui.icon(figbar, ui.Icon_App(app), {at, 0, ui.ICON_COLUMNS, 1}, 0)
            }
        }
        if .LEFT in clicked(figbar, fmt.tprintf("tag %d", number), rect) {
            source_publish(&figbar.source, "oranger/tag", fmt.tprintf("tag=%d", number))
        }
        column += width
    }
}

// ------------------------------------------------------------------ tray

tray_items :: proc(figbar: ^Figbar) -> []string {
    items := make([dynamic]string, context.temp_allocator)
    for topic, payload in figbar.source.facts {
        if strings.has_prefix(topic, "tray/") && kipp.value(payload, "state") == "registered" {
            append(&items, topic)
        }
    }
    slice.sort(items[:])
    return items[:]
}

tray_draw :: proc(figbar: ^Figbar, column: i32) {
    for topic, index in tray_items(figbar) {
        tray_item_draw(figbar, topic, column + 1 + i32(index) * (ui.ICON_COLUMNS + 1))
    }
}

// One tray icon at column: its pixmap, else its icon name. Left click activates, middle is
// secondary, right asks for the menu.
tray_item_draw :: proc(figbar: ^Figbar, topic: string, column: i32) {
    colors := ui.palette(figbar)
    payload := figbar.source.facts[topic]
    rect := mu.Rect{column, 0, ui.ICON_COLUMNS, 1}
    pixmap, name, folder := kipp.value(payload, "pixmap"), kipp.value(payload, "icon"), kipp.value(payload, "icon_path")
    switch {
    case pixmap != "":               ui.icon(figbar, ui.Icon_Path(pixmap), rect, colors[BAR])
    case name != "" && folder != "": ui.icon(figbar, ui.Icon_Name_In{folder, name}, rect, colors[BAR])
    case name != "":                 ui.icon(figbar, ui.Icon_Name(name), rect, colors[BAR])
    case:              mu.draw_text(figbar.ctx, nil, "?", {column, 0}, ui.color(colors[DIM]))
    }
    pressed := clicked(figbar, topic, rect)
    item := topic[len("tray/"):]
    menu := .RIGHT in pressed || (.LEFT in pressed && kipp.value(payload, "is_menu") == "1")
    switch {
    case menu && has_menu(figbar, topic): popup_toggle(figbar, "figbar-tray-menu", item)
    // the few applications that draw their own menu
    case menu:               source_publish(&figbar.source, "tray/request", "action=menu", fmt.tprintf("item=%s", item))
    case .LEFT in pressed:   source_publish(&figbar.source, "tray/request", "action=activate", fmt.tprintf("item=%s", item))
    case .MIDDLE in pressed: source_publish(&figbar.source, "tray/request", "action=secondary", fmt.tprintf("item=%s", item))
    }
}

has_menu :: proc(figbar: ^Figbar, topic: string) -> bool {
    entries := fmt.tprintf("%s/menu/", topic)
    for fact in figbar.source.facts {
        if strings.has_prefix(fact, entries) {
            return true
        }
    }
    return false
}

// ---------------------------------------------------------------- popups

// Opens the popup these arguments start, or closes it when it is the one open; another open one
// closes first. Each figbar-NAME takes kippsrv's socket, then its own argument.
popup_toggle :: proc(figbar: ^Figbar, name: string, argument: ..string) {
    figbar.toggled = true
    popup_reap(figbar)
    arguments := make([dynamic]string, context.temp_allocator)
    append(&arguments, "sc2host", name, figbar.source.client.path)
    append(&arguments, ..argument)
    key := strings.join(arguments[:], " ", context.temp_allocator)
    open, is_open := figbar.popup.?
    same := is_open && open.arguments == key
    popup_close(figbar)
    if same {
        return
    }
    if process, started := ui.program_start(arguments[:]); started {
        figbar.popup = Popup{strings.clone(key), process}
    }
}

popup_close :: proc(figbar: ^Figbar) {
    if open, is_open := figbar.popup.?; is_open {
        posix.kill(open.process, .SIGTERM)
        posix.waitpid(open.process, nil, {})
        delete(open.arguments)
        figbar.popup = nil
    }
}

// Forgets the popup once it has closed itself, on Escape or when it lost the keyboard.
popup_reap :: proc(figbar: ^Figbar) {
    if open, is_open := figbar.popup.?; is_open && posix.waitpid(open.process, nil, {.NOHANG}) == open.process {
        delete(open.arguments)
        figbar.popup = nil
    }
}

// (hole bar-monitors :tags (bar post-release-feature) :sev gap) one bar, on the output the compositor picks; each monitor should have its own, and sc2's placement cannot name an output yet.
