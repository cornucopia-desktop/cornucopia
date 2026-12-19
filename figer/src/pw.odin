// :pw, audio through pactl: the default output and input with their volume and mute, and the
// streams. Enter on a stream opens it in place, with its own volume and mute.
package figer

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import ui "libs:libsc2ui/src"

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
pw_watch := Watch{ignored = " on client "}  // each pactl is a client, so a read would start the next
pw_read := Read(Pw_Part){begin = pw_read_begin, take = pw_take, show = pw_show, watched = true}
pw_report: Pw_Report

@(init)
pw_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"pw", paged(pw_page, &pw, pw_start, pw_fill, pw_act, watched = true), false})
}

pw_start :: proc(figer: ^Figer) {
    pw.streams.form = pw_item_page.controls
    watch_start(figer, &pw_watch, "env", "LC_ALL=C", "pactl", "subscribe")  // untranslated, for ignored
    read_start(&pw_read)
}

pw_fill :: proc(figer: ^Figer, query: string) {
    if watch_changed(&pw_watch) {
        read_follow(&pw_read)
    }
    read_end(figer, &pw_read)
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
    case Item_Change:
        index, item := fmt.tprint(pw_rows[event.row].listed.index), pw_rows[event.row].form
        switch event.name {
        case "volume":
            pw_change("set-sink-input-volume", index, pw_percent(item.volume))
        case "mute":
            pw_change("set-sink-input-mute", index, item.mute ? "1" : "0")
        }
    }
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
    pw_change(..arguments[:])
}

// Runs pactl with arguments, then reads pw again.
pw_change :: proc(arguments: ..string) {
    read_change_start(&pw_read, ..pactl_command(arguments))
}

pw_percent :: proc(level: int) -> string {
    return fmt.tprintf("%d%%", level)
}

// What a job of a read is for.
Pw_Part :: enum {
    Info,
    Sinks,
    Sources,
    Streams,
}

// What one read took.
Pw_Report :: struct {
    info:             Pactl_Info,
    sinks, sources:   []Pactl_Device,
    streams:          []Pactl_Stream,
    failed:           bool,  // a part did not run or gave no JSON
}

pw_read_begin :: proc() {
    pw_report = {}
    read_job_start(&pw_read, .Info, ..pactl_command({"info"}))
    read_job_start(&pw_read, .Sinks, ..pactl_command({"list", "sinks"}))
    read_job_start(&pw_read, .Sources, ..pactl_command({"list", "sources"}))
    read_job_start(&pw_read, .Streams, ..pactl_command({"list", "sink-inputs"}))
}

pw_take :: proc(figer: ^Figer, part: Pw_Part, output: string, ran: bool) {
    if !ran {
        pw_report.failed = true
        return
    }
    allocator := read_allocator(&pw_read)
    read: bool
    switch part {
    case .Info:
        read = pactl_json(figer, output, &pw_report.info, allocator)
    case .Sinks:
        read = pactl_json(figer, output, &pw_report.sinks, allocator)
    case .Sources:
        read = pactl_json(figer, output, &pw_report.sources, allocator)
    case .Streams:
        read = pactl_json(figer, output, &pw_report.streams, allocator)
    }
    pw_report.failed |= !read
}

// The devices and streams read into pw. A failed read leaves them empty.
pw_show :: proc() {
    allocator := read_allocator(&pw_read)
    pw_sinks = make([dynamic]Pactl_Device, allocator)
    pw_sources = make([dynamic]Pactl_Device, allocator)
    pw_rows = nil
    pw.output.choices = make([dynamic]string, allocator)
    pw.input.choices = make([dynamic]string, allocator)
    pw.streams.items = make([dynamic]Outline_Item, allocator)
    pw.streams.stale = true
    if pw_report.failed {
        return
    }
    append(&pw_sinks, ..pw_report.sinks)
    for source in pw_report.sources {
        if source.monitor_source == "" {
            append(&pw_sources, source)
        }
    }
    pw.output_volume, pw.output_mute = pw_cycle_fill(&pw.output, pw_sinks[:], pw_report.info.default_sink_name)
    pw.input_volume, pw.input_mute = pw_cycle_fill(&pw.input, pw_sources[:], pw_report.info.default_source_name)
    pw_rows = make([]Pw_Row, len(pw_report.streams), allocator)
    for stream, index in pw_report.streams {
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

// Reads pactl's JSON output into into.
pactl_json :: proc(figer: ^Figer, output: string, into: ^$T, allocator: runtime.Allocator) -> bool {
    if error := json.unmarshal_string(output, into, allocator = allocator); error != nil {
        say(figer, fmt.tprint("pactl gave no JSON:", error))
        return false
    }
    return true
}

pactl_command :: proc(arguments: []string) -> []string {
    command := make([dynamic]string, context.temp_allocator)
    append(&command, "pactl", "-f", "json")
    append(&command, ..arguments)
    return command[:]
}
