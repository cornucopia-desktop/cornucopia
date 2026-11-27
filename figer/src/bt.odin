// :bt, bluetooth through bluetoothctl: the adapter's power, a scan, the paired devices and the
// others a scan found. Enter on a paired device opens it in place: Connected and Trusted connect,
// disconnect, trust and untrust it, and Remove unpairs it. Enter on a found one pairs it in the
// terminal, where bluetoothctl's agent asks.
package figer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import ui "../../libsc2ui/src"

BT_TIMEOUT :: "15"  // bluetoothctl waits forever with no bluetoothd
BT_SCAN_SECONDS :: "10"

Bt :: struct {
    power:   bool,
    devices: Outline,  // paired, the connected first
    found:   Rows,     // not paired
}

// An open device's form.
Bt_Item :: struct {
    connected: bool,
    trusted:   bool,
}

Bt_Device :: struct {
    address, name:      string,
    icon:               ui.Icon,
    connected, trusted: bool,
    battery:            Maybe(int),
}

// What a job of a read is for.
Bt_Part :: enum {
    Show,
    Devices,
    Paired,
    Info,
}

// What one read took.
Bt_Report :: struct {
    power:  bool,
    known:  [dynamic]Bt_Device,  // every device bluez knows, from devices
    paired: [dynamic]string,     // addresses
    info:   [dynamic]Bt_Device,  // the paired ones, from info
}

bt: Bt
bt_read := Read(Bt_Part){begin = bt_read_begin, take = bt_take, show = bt_show}
bt_report: Bt_Report
bt_watch: Watch
bt_read_started: bool
bt_listed_devices, bt_listed_found: [dynamic]Bt_Device  // in the order of the lists' rows
bt_items: []Bt_Item                                     // the listed devices' forms
bt_opened: map[string]bool                              // by address, so it outlives a read

@(init)
bt_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"bt", paged(bt_page, &bt, bt_fill, bt_act)})
}

bt_fill :: proc(figer: ^Figer, query: string) {
    watch_start(figer, &bt_watch, "dbus-monitor", "--system", "type='signal',sender='org.bluez'")
    if !bt_read_started {
        bt.devices.form = bt_item_page.controls
    }
    if !bt_read_started || watch_changed(&bt_watch) {
        bt_read_started = true
        read_start(&bt_read)
    }
    read_end(figer, &bt_read)
}

bt_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Change:
        read_change_start(&bt_read, ..bt_command("power", bt.power ? "on" : "off"))
    case Press:
        read_change_start(&bt_read, "bluetoothctl", "--timeout", BT_SCAN_SECONDS, "scan", "on")
        say(figer, fmt.tprint("scanning for", BT_SCAN_SECONDS, "s"))
    case Pick:
        switch event.name {
        case "devices":
            outline_flip(&bt.devices, event.row, &bt_opened, bt_listed_devices[event.row].address)
        case "found":
            run(figer, fmt.tprintf("bash -c 'exec bluetoothctl --init-script <(echo pair %s)'", bt_listed_found[event.row].address))
        }
    case Item_Change:
        address := bt_listed_devices[event.row].address
        item := bt_items[event.row]
        switch event.name {
        case "connected":
            read_change_start(&bt_read, ..bt_command(item.connected ? "connect" : "disconnect", address))
        case "trusted":
            read_change_start(&bt_read, ..bt_command(item.trusted ? "trust" : "untrust", address))
        }
    case Item_Press:
        read_change_start(&bt_read, ..bt_command("remove", bt_listed_devices[event.row].address))
    }
}

bt_command :: proc(arguments: ..string) -> []string {
    command := make([dynamic]string, context.temp_allocator)
    append(&command, "bluetoothctl", "--timeout", BT_TIMEOUT)
    append(&command, ..arguments)
    return command[:]
}

bt_read_begin :: proc() {
    allocator := read_allocator(&bt_read)
    bt_report = {
        known  = make([dynamic]Bt_Device, allocator),
        paired = make([dynamic]string, allocator),
        info   = make([dynamic]Bt_Device, allocator),
    }
    read_job_start(&bt_read, .Show, ..bt_command("show"))
    read_job_start(&bt_read, .Devices, ..bt_command("devices"))
    read_job_start(&bt_read, .Paired, ..bt_command("devices", "Paired"))
}

bt_take :: proc(figer: ^Figer, part: Bt_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&bt_read)
    switch part {
    case .Show:
        // bluetoothctl exits 0 here too
        if strings.contains(output, "No default controller available") {
            say(figer, "no bluetooth adapter")
        }
        powered, _ := field_value(output, "Powered")
        bt_report.power = powered == "yes"
    case .Devices:
        bt_devices_read(&bt_report.known, output, allocator)
    case .Paired:
        bt_paired_read(output, allocator)
    case .Info:
        append(&bt_report.info, bt_info_read(output, allocator))
    }
}

// Each paired device gets an info read, in the same read.
bt_paired_read :: proc(output: string, allocator: runtime.Allocator) {
    paired := make([dynamic]Bt_Device, context.temp_allocator)
    bt_devices_read(&paired, output, allocator)
    for device in paired {
        append(&bt_report.paired, device.address)
        read_job_start(&bt_read, .Info, ..bt_command("info", device.address))
    }
}

// `devices`: "Device <address> <name>" lines.
bt_devices_read :: proc(devices: ^[dynamic]Bt_Device, output: string, allocator: runtime.Allocator) {
    text := output
    for line in strings.split_lines_iterator(&text) {
        if !strings.has_prefix(line, "Device ") {
            continue
        }
        address, _, name := strings.partition(line[len("Device "):], " ")
        if bt_is_address(address) {
            append(devices, Bt_Device{address = strings.clone(address, allocator), name = strings.clone(name, allocator)})
        }
    }
}

// `info <address>`. "Battery Percentage: 0x50 (80)" is there only while connected.
bt_info_read :: proc(output: string, allocator: runtime.Allocator) -> Bt_Device {
    address, _, _ := strings.partition(strings.trim_prefix(output, "Device "), " ")
    alias, _ := field_value(output, "Alias")
    connected, _ := field_value(output, "Connected")
    trusted, _ := field_value(output, "Trusted")
    device := Bt_Device {
        address   = strings.clone(address, allocator),
        name      = strings.clone(alias, allocator),
        connected = connected == "yes",
        trusted   = trusted == "yes",
    }
    if icon, found := field_value(output, "Icon"); found {
        device.icon = ui.Icon_Name(strings.clone(icon, allocator))
    }
    if battery, found := field_value(output, "Battery Percentage"); found {
        _, _, decimal := strings.partition(battery, "(")
        if percent, ok := strconv.parse_int(strings.trim_suffix(decimal, ")")); ok {
            device.battery = percent
        }
    }
    return device
}

// Six hex pairs, so safe on a shell line.
bt_is_address :: proc(text: string) -> bool {
    if len(text) != 17 {
        return false
    }
    for character, index in text {
        hex := (character >= '0' && character <= '9') || (character >= 'a' && character <= 'f') || (character >= 'A' && character <= 'F')
        if index % 3 == 2 ? character != ':' : !hex {
            return false
        }
    }
    return true
}

// The paired devices, the connected first, then the rest bluez knows.
bt_show :: proc() {
    allocator := read_allocator(&bt_read)
    bt.power = bt_report.power
    bt.devices.items = make([dynamic]Outline_Item, allocator)
    bt.found.items = make([dynamic]ui.Item, allocator)
    bt_listed_devices = make([dynamic]Bt_Device, allocator)
    bt_listed_found = make([dynamic]Bt_Device, allocator)
    slice.sort_by(bt_report.info[:], proc(first, second: Bt_Device) -> bool { return first.name < second.name })
    for connected in ([?]bool{true, false}) {
        for device in bt_report.info {
            if device.connected == connected {
                append(&bt_listed_devices, device)
            }
        }
    }
    bt_items = make([]Bt_Item, len(bt_listed_devices), allocator)
    for device, index in bt_listed_devices {
        bt_items[index] = {device.connected, device.trusted}
        append(&bt.devices.items, Outline_Item{label = bt_device_label(device, allocator), open = bt_opened[device.address], record = &bt_items[index], icon = device.icon})
    }
    for device in bt_report.known {
        if !slice.contains(bt_report.paired[:], device.address) {
            append(&bt.found.items, ui.Item{nil, device.name})
            append(&bt_listed_found, device)
        }
    }
}

// "soundcore AeroFit 2 · connected · 80%"
bt_device_label :: proc(device: Bt_Device, allocator: runtime.Allocator) -> string {
    label := fmt.aprint(device.name, "·", device.connected ? "connected" : "paired", allocator = allocator)
    if percent, found := device.battery.?; found {
        return fmt.aprintf("%s · %d%%", label, percent, allocator = allocator)
    }
    return label
}
