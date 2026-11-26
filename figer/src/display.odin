// :display, monitors through wlr-output-management, which display.c speaks (ws.md decision 16).
// Enter on a monitor opens it in place: On, Mode, Scale and Rotation apply at once, and last until
// the compositor restarts. A query finds monitors by connector or description.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import ui "../../libsc2ui/src"

foreign import display_library {"../build/libdisplay.a", "system:wayland-client", "system:m"}

DISPLAY_NAME :: 64
DISPLAY_DESCRIPTION :: 128
DISPLAY_MODES :: 96
DISPLAY_HEADS :: 16
DISPLAY_SCALES :: [?]f64{1, 1.25, 1.5, 1.75, 2, 2.5, 3}
DISPLAY_ROTATIONS := [?]string{"normal", "90", "180", "270", "flipped", "flipped 90", "flipped 180", "flipped 270"}  // wl_output_transform's order

Display_Handle :: struct {}

// display.h's display_mode and display_head, field for field.
Display_Mode :: struct {
    width, height: i32,
    refresh:       i32,  // mHz; 0 when the compositor gives none
    preferred:     bool,
}

Display_Head :: struct {
    name:        [DISPLAY_NAME]u8,
    description: [DISPLAY_DESCRIPTION]u8,
    enabled:     bool,
    mode:        i32,  // the current one's index in modes, while enabled
    x, y:        i32,
    transform:   i32,
    scale:       f64,
    modes:       [DISPLAY_MODES]Display_Mode,
    mode_count:  i32,
}
#assert(size_of(Display_Head) == 1768)  // as display.c asserts

Display_Outcome :: enum i32 {
    Applied,
    Failed,
    Cancelled,
}

@(default_calling_convention = "c")
foreign display_library {
    display_open :: proc() -> ^Display_Handle ---
    display_wait :: proc(handle: ^Display_Handle) -> bool ---
    display_changed :: proc(handle: ^Display_Handle) -> bool ---
    display_heads_take :: proc(handle: ^Display_Handle, heads: [^]Display_Head, capacity: uint) -> uint ---
    display_apply :: proc(handle: ^Display_Handle, heads: [^]Display_Head, count: uint) ---
    display_outcome_take :: proc(handle: ^Display_Handle, outcome: ^Display_Outcome) -> bool ---
}

Display :: struct {
    monitors: Outline,
}

// An open monitor's form.
Display_Item :: struct {
    enabled:  bool,
    mode:     Cycle,
    scale:    Cycle,
    rotation: Cycle,
}

display: Display
display_handle: ^Display_Handle
display_heads: [DISPLAY_HEADS]Display_Head  // as last taken, sorted by name
display_head_count: int
display_listed: [dynamic]int           // the head of each item
display_items: [dynamic]Display_Item  // the listed ones' forms
display_texts: virtual.Arena          // the items' labels and choices, until the next list
display_opened: map[string]bool       // by name, so it outlives a change and a query
display_query: string
display_started: bool

@(init)
display_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"display", paged(display_page, &display, display_fill, display_act)})
}

display_fill :: proc(figer: ^Figer, query: string) {
    if !display_started {
        display_started = true
        display.monitors.form = display_item_page.controls
        display_handle = display_open()
        if display_handle == nil {
            say(figer, "the compositor gives no wlr-output-management, so no monitors")
            return
        }
        ui.reader_start(display_handle, proc(handle: ^Display_Handle) -> bool { return display_wait(handle) })
    }
    if display_handle == nil {
        return
    }
    outcome: Display_Outcome
    if display_outcome_take(display_handle, &outcome) {
        switch outcome {
        case .Applied:
        case .Failed:
            say(figer, "the compositor refused that layout")
            display_list()
        case .Cancelled:
            say(figer, "the monitors changed first; try again")
            display_list()
        }
    }
    if display_changed(display_handle) {
        display_head_count = int(display_heads_take(display_handle, &display_heads[0], DISPLAY_HEADS))
        slice.sort_by(display_heads[:display_head_count], proc(first, second: Display_Head) -> bool { return display_name(first) < display_name(second) })
        display_list()
    }
    if query != display_query {
        delete(display_query)
        display_query = strings.clone(query)
        display.monitors.cursor = 0
        display_list()
    }
}

display_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        name := display_name(display_heads[display_listed[event.row]])
        open := !display_opened[name]
        if name not_in display_opened {
            name = strings.clone(name)
        }
        display_opened[name] = open
        display.monitors.items[event.row].open = open
    case Item_Change:
        index := display_listed[event.row]
        item := display_items[event.row]
        if !item.enabled && display_enabled_count() == 1 && display_heads[index].enabled {
            say(figer, "this is the last monitor on")
            display_list()
            return
        }
        wanted := display_heads
        head := &wanted[index]
        // (hole display-position :tags figer :sev gap) a monitor's place cannot be changed; x and y go back as they came, so a monitor turned on may overlap another.
        head.enabled = item.enabled
        head.mode = i32(item.mode.chosen)
        head.scale = display_scales(head.scale)[item.scale.chosen]
        head.transform = i32(item.rotation.chosen)
        display_apply(display_handle, &wanted[0], uint(display_head_count))
    }
}

display_enabled_count :: proc() -> int {
    count := 0
    for head in display_heads[:display_head_count] {
        count += int(head.enabled)
    }
    return count
}

// The rows for the query: with none, every monitor.
display_list :: proc() {
    clear(&display.monitors.items)
    clear(&display_listed)
    clear(&display_items)
    virtual.arena_free_all(&display_texts)
    allocator := virtual.arena_allocator(&display_texts)
    wanted := strings.to_lower(display_query, context.temp_allocator)
    for &head, index in display_heads[:display_head_count] {
        text := strings.to_lower(strings.concatenate({display_name(head), " ", display_description(head)}, context.temp_allocator), context.temp_allocator)
        if strings.contains(text, wanted) {
            append(&display_listed, index)
            append(&display_items, display_item_make(&head, allocator))
        }
    }
    // after the appends, which can move display_items
    for index, row in display_listed {
        head := display_heads[index]
        append(&display.monitors.items, Outline_Item{display_label(head, allocator), display_opened[display_name(head)], &display_items[row]})
    }
}

display_item_make :: proc(head: ^Display_Head, allocator: runtime.Allocator) -> Display_Item {
    item := Display_Item{enabled = head.enabled}
    item.mode.choices = make([dynamic]string, allocator)
    for mode, index in head.modes[:head.mode_count] {
        append(&item.mode.choices, display_mode_label(mode, allocator))
        if head.enabled ? index == int(head.mode) : mode.preferred {
            item.mode.chosen = index
        }
    }
    item.scale.choices = make([dynamic]string, allocator)
    for scale, index in display_scales(head.scale) {
        append(&item.scale.choices, fmt.aprintf("%g", scale, allocator = allocator))
        if scale == head.scale {
            item.scale.chosen = index
        }
    }
    item.rotation.choices = make([dynamic]string, allocator)
    for rotation in DISPLAY_ROTATIONS {
        append(&item.rotation.choices, rotation)
    }
    item.rotation.chosen = int(head.transform)
    return item
}

// DISPLAY_SCALES with current among them, in order, until the frame's end.
display_scales :: proc(current: f64) -> []f64 {
    scales := make([dynamic]f64, context.temp_allocator)
    for scale in DISPLAY_SCALES {
        append(&scales, scale)
    }
    if !slice.contains(scales[:], current) {
        append(&scales, current)
        slice.sort(scales[:])
    }
    return scales[:]
}

// "2560×1440 @ 143.97 Hz, preferred"
display_mode_label :: proc(mode: Display_Mode, allocator: runtime.Allocator) -> string {
    size := fmt.tprintf("%d×%d", mode.width, mode.height)
    if mode.refresh != 0 {
        size = fmt.tprintf("%s @ %.2f Hz", size, f64(mode.refresh) / 1000)
    }
    return strings.concatenate({size, mode.preferred ? ", preferred" : ""}, allocator)
}

// "● DP-1 · 2560×1440 @ 143.97 Hz · scale 1.5 · 90 · Dell Inc. DELL U2720Q"
display_label :: proc(head: Display_Head, allocator: runtime.Allocator) -> string {
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, strings.concatenate({head.enabled ? "●" : "○", " ", display_name(head)}, context.temp_allocator))
    if head.enabled {
        if head.mode < head.mode_count {
            append(&parts, display_mode_label(head.modes[head.mode], context.temp_allocator))
        }
        append(&parts, fmt.tprintf("scale %g", head.scale))
        if head.transform != 0 {
            append(&parts, DISPLAY_ROTATIONS[head.transform])
        }
    } else {
        append(&parts, "off")
    }
    append(&parts, display_description(head))
    return strings.join(parts[:], " · ", allocator)
}

display_name :: proc(head: Display_Head) -> string {
    head := head
    return strings.clone(strings.truncate_to_byte(string(head.name[:]), 0), context.temp_allocator)
}

display_description :: proc(head: Display_Head) -> string {
    head := head
    return strings.clone(strings.truncate_to_byte(string(head.description[:]), 0), context.temp_allocator)
}
