// :pw, audio through pactl: the default output and input with their volume and mute, and the
// streams. Enter on a stream opens it in place, with its own volume and mute.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import ui "../../libsc2ui/src"

Pw :: struct {
    output:        Cycle,
    output_volume: int,
    output_mute:   bool,
    input:         Cycle,
    input_volume:  int,
    input_mute:    bool,
    streams:       Outline,
}

// An open stream's form.
Pw_Item :: struct {
    volume: int,
    mute:   bool,
}

// A stream, and its form.
Pw_Row :: struct {
    listed: Pactl_Stream,
    form:   Pw_Item,
}

// The fields read from pactl -f json.
Pactl_Info :: struct {
    default_sink_name, default_source_name: string,
}

Pactl_Device :: struct {
    name, description: string,
    monitor_source:    string,  // on a source, the sink it monitors
    mute:              bool,
    volume:            map[string]Pactl_Volume,  // by channel
}

Pactl_Stream :: struct {
    index:      int,
    mute:       bool,
    volume:     map[string]Pactl_Volume,
    properties: map[string]string,
}

Pactl_Volume :: struct {
    value_percent: string,
}

pw: Pw
pw_sinks, pw_sources: [dynamic]Pactl_Device  // in the order of the cycles' choices
pw_rows: []Pw_Row                             // in the order of the outline's items
pw_read_done: bool
pw_watch: Watch
pw_arena: virtual.Arena  // what the last read holds; the next frees it

@(init)
pw_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"pw", paged(pw_page, &pw, pw_fill, pw_act)})
}

pw_fill :: proc(figer: ^Figer, query: string) {
    watch_start(figer, &pw_watch, "pactl", "subscribe")
    if !pw_read_done {
        pw.streams.form = pw_item_page.controls
    }
    if !pw_read_done || watch_changed(&pw_watch) {
        pw_read(figer)
        pw_read_done = true
    }
}

pw_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Change:
        switch event.name {
        case "output":
            pw_device_set(figer, pw_sinks[:], pw.output, "set-default-sink")
        case "output_volume":
            pw_device_set(figer, pw_sinks[:], pw.output, "set-sink-volume", pw_percent(pw.output_volume))
        case "output_mute":
            pw_device_set(figer, pw_sinks[:], pw.output, "set-sink-mute", pw.output_mute ? "1" : "0")
        case "input":
            pw_device_set(figer, pw_sources[:], pw.input, "set-default-source")
        case "input_volume":
            pw_device_set(figer, pw_sources[:], pw.input, "set-source-volume", pw_percent(pw.input_volume))
        case "input_mute":
            pw_device_set(figer, pw_sources[:], pw.input, "set-source-mute", pw.input_mute ? "1" : "0")
        }
    case Pick:
        outline_flip(&pw.streams, event.row)
        return
    case Item_Change:
        index, item := fmt.tprint(pw_rows[event.row].listed.index), pw_rows[event.row].form
        switch event.name {
        case "volume":
            pactl(figer, "set-sink-input-volume", index, pw_percent(item.volume))
        case "mute":
            pactl(figer, "set-sink-input-mute", index, item.mute ? "1" : "0")
        }
    }
    pw_read(figer)
}

// Runs pactl VERB on the device the cycle has chosen, then values.
pw_device_set :: proc(figer: ^Figer, devices: []Pactl_Device, cycle: Cycle, verb: string, values: ..string) {
    if len(devices) == 0 {
        say(figer, "pw: no such device")
        return
    }
    arguments := make([dynamic]string, context.temp_allocator)
    append(&arguments, verb, devices[cycle.chosen].name)
    append(&arguments, ..values)
    pactl(figer, ..arguments[:])
}

pw_percent :: proc(level: int) -> string {
    return fmt.tprintf("%d%%", level)
}

// Reads the devices and streams into pw anew. A failed read leaves them empty.
pw_read :: proc(figer: ^Figer) {
    virtual.arena_free_all(&pw_arena)
    allocator := virtual.arena_allocator(&pw_arena)
    pw_sinks = make([dynamic]Pactl_Device, allocator)
    pw_sources = make([dynamic]Pactl_Device, allocator)
    pw_rows = nil
    pw.output.choices = make([dynamic]string, allocator)
    pw.input.choices = make([dynamic]string, allocator)
    pw.streams.items = make([dynamic]Outline_Item, allocator)

    info: Pactl_Info
    sinks, sources: []Pactl_Device
    streams: []Pactl_Stream
    if !pactl_read(figer, &info, allocator, "info") ||
       !pactl_read(figer, &sinks, allocator, "list", "sinks") ||
       !pactl_read(figer, &sources, allocator, "list", "sources") ||
       !pactl_read(figer, &streams, allocator, "list", "sink-inputs") {
        return
    }
    append(&pw_sinks, ..sinks)
    for source in sources {
        if source.monitor_source == "" {
            append(&pw_sources, source)
        }
    }
    pw.output_volume, pw.output_mute = pw_cycle_fill(&pw.output, pw_sinks[:], info.default_sink_name)
    pw.input_volume, pw.input_mute = pw_cycle_fill(&pw.input, pw_sources[:], info.default_source_name)
    pw_rows = make([]Pw_Row, len(streams), allocator)
    for stream, index in streams {
        icon: ui.Icon
        if binary, found := stream.properties["application.process.binary"]; found {
            icon = ui.Icon_App(binary)
        }
        pw_rows[index] = {stream, {pactl_percent(stream.volume), stream.mute}}
        append(&pw.streams.items, Outline_Item{key = fmt.aprint(stream.index, allocator = allocator), label = pw_stream_label(stream, allocator), record = &pw_rows[index].form, icon = icon})
    }
}

// The devices as the cycle's choices, the default chosen; its volume and mute.
pw_cycle_fill :: proc(cycle: ^Cycle, devices: []Pactl_Device, default_name: string) -> (volume: int, mute: bool) {
    cycle.chosen = 0
    for device, index in devices {
        append(&cycle.choices, device.description)
        if device.name == default_name {
            cycle.chosen = index
        }
    }
    if len(devices) == 0 {
        return
    }
    return pactl_percent(devices[cycle.chosen].volume), devices[cycle.chosen].mute
}

// "Firefox: Home 100%", with "muted" after a muted one's.
pw_stream_label :: proc(stream: Pactl_Stream, allocator: runtime.Allocator) -> string {
    names := make([dynamic]string, context.temp_allocator)
    for key in ([?]string{"application.name", "media.name"}) {
        if name, found := stream.properties[key]; found {
            append(&names, name)
        }
    }
    name := strings.join(names[:], ": ", context.temp_allocator)
    return fmt.aprintf("%s %d%%%s", name, pactl_percent(stream.volume), stream.mute ? " muted" : "", allocator = allocator)
}

// The loudest channel's percent.
pactl_percent :: proc(volume: map[string]Pactl_Volume) -> int {
    loudest := 0
    for _, channel in volume {
        percent, _ := strconv.parse_int(strings.trim_suffix(channel.value_percent, "%"))
        loudest = max(loudest, percent)
    }
    return loudest
}

// Runs pactl -f json with arguments and reads its JSON into into.
pactl_read :: proc(figer: ^Figer, into: ^$T, allocator: runtime.Allocator, arguments: ..string) -> bool {
    return command_read_json(figer, into, allocator, ..pactl_command(arguments))
}

// Runs pactl -f json with arguments.
pactl :: proc(figer: ^Figer, arguments: ..string) -> (output: []byte, ran: bool) {
    return command_run(figer, ..pactl_command(arguments))
}

pactl_command :: proc(arguments: []string) -> []string {
    command := make([dynamic]string, context.temp_allocator)
    append(&command, "pactl", "-f", "json")
    append(&command, ..arguments)
    return command[:]
}
