// :bt, bluetooth through bluetoothctl: the adapter's power, a scan, the paired devices and the
// others a scan found. Enter disconnects a connected device, trusts and connects a paired one, and
// pairs a new one in the terminal, where bluetoothctl's agent asks.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import ui "../../libsc2ui/src"

BT_TIMEOUT :: "15"  // bluetoothctl waits forever with no bluetoothd
BT_SCAN_SECONDS :: "10"

Bt :: struct {
    power:   bool,
    devices: Rows,  // paired, the connected first
    found:   Rows,  // not paired
}

Bt_Device :: struct {
    address, name:      string,
    icon:               ui.Icon,
    connected, trusted: bool,
    battery:             Maybe(int),
}

// What a job of bt's is for.
Bt_Work :: enum {
    Show,
    Devices,
    Paired,
    Info,
    Change,
    Scan,
}

Bt_Job :: struct {
    work: Bt_Work,
    job:  ^Job,
}

// One read of the adapter and the devices, put on the page when its last job ends.
Bt_Read :: struct {
    power:  bool,
    known:  [dynamic]Bt_Device,  // every device bluez knows, from devices
    paired: [dynamic]string,     // addresses
    info:   [dynamic]Bt_Device,  // the paired ones, from info
}

bt: Bt
bt_jobs: [dynamic]Bt_Job
bt_watch: Watch
bt_read: Bt_Read
bt_read_started, bt_read_again: bool
bt_listed_devices, bt_listed_found: [dynamic]Bt_Device  // in the order of the lists' rows
bt_arenas: [2]virtual.Arena  // one holds what the page shows, the other the read
bt_arena_reading: int

@(init)
bt_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"bt", paged(bt_page, &bt, bt_fill, bt_act)})
}

bt_fill :: proc(figer: ^Figer, query: string) {
    watch_start(figer, &bt_watch, "dbus-monitor", "--system", "type='signal',sender='org.bluez'")
    if !bt_read_started || watch_changed(&bt_watch) {
        bt_read_started = true
        bt_read_start()
    }
    bt_jobs_end(figer)
}

bt_act :: proc(figer: ^Figer, event: Event) {
    switch event in event {
    case Change:
        bt_job_start(.Change, "power", bt.power ? "on" : "off")
    case Press:
        for entry in bt_jobs {
            if entry.work == .Scan {
                say(figer, "scanning")
                return
            }
        }
        append(&bt_jobs, Bt_Job{.Scan, job_start("bluetoothctl", "--timeout", BT_SCAN_SECONDS, "scan", "on")})
        say(figer, fmt.tprint("scanning for", BT_SCAN_SECONDS, "s"))
    case Pick:
        // (hole bt-remove :tags figer :sev polish) a paired device cannot be removed or untrusted; a list row takes only enter.
        switch event.name {
        case "devices":
            device := bt_listed_devices[event.row]
            if device.connected {
                bt_job_start(.Change, "disconnect", device.address)
                return
            }
            if !device.trusted {
                bt_job_start(.Change, "trust", device.address)
            }
            bt_job_start(.Change, "connect", device.address)
        case "found":
            run(figer, fmt.tprintf("bash -c 'exec bluetoothctl --init-script <(echo pair %s)'", bt_listed_found[event.row].address))
        }
    }
}

bt_job_start :: proc(work: Bt_Work, arguments: ..string) {
    command := make([dynamic]string, context.temp_allocator)
    append(&command, "bluetoothctl", "--timeout", BT_TIMEOUT)
    append(&command, ..arguments)
    append(&bt_jobs, Bt_Job{work, job_start(..command[:])})
}

bt_reading :: proc() -> bool {
    for entry in bt_jobs {
        if entry.work != .Change && entry.work != .Scan {
            return true
        }
    }
    return false
}

// Starts a read, or marks one to follow the read running.
bt_read_start :: proc() {
    if bt_reading() {
        bt_read_again = true
        return
    }
    virtual.arena_free_all(&bt_arenas[bt_arena_reading])
    allocator := virtual.arena_allocator(&bt_arenas[bt_arena_reading])
    bt_read = {
        known  = make([dynamic]Bt_Device, allocator),
        paired = make([dynamic]string, allocator),
        info   = make([dynamic]Bt_Device, allocator),
    }
    bt_job_start(.Show, "show")
    bt_job_start(.Devices, "devices")
    bt_job_start(.Paired, "devices", "Paired")
}

// Takes each ended job; when a read's last job ends, the read goes on the page.
bt_jobs_end :: proc(figer: ^Figer) {
    was_reading := bt_reading()
    allocator := virtual.arena_allocator(&bt_arenas[bt_arena_reading])
    for index := len(bt_jobs) - 1; index >= 0; index -= 1 {
        entry := bt_jobs[index]
        if !job_ended(entry.job) {
            continue
        }
        ordered_remove(&bt_jobs, index)
        bytes, ran := job_end(figer, entry.job)
        output := string(bytes)
        switch entry.work {
        case .Show:
            powered, _ := field_value(output, "Powered")
            bt_read.power = ran && powered == "yes"
        case .Devices:
            if ran {
                bt_devices_read(&bt_read.known, output, allocator)
            }
        case .Paired:
            if ran {
                bt_paired_read(output, allocator)
            }
        case .Info:
            if ran {
                append(&bt_read.info, bt_info_read(output, allocator))
            }
        case .Change, .Scan:
            bt_read_start()
        }
    }
    if was_reading && !bt_reading() {
        bt_read_show()
        if bt_read_again {
            bt_read_again = false
            bt_read_start()
        }
    }
}

// Each paired device gets an info read, in the same read.
bt_paired_read :: proc(output: string, allocator: runtime.Allocator) {
    paired := make([dynamic]Bt_Device, context.temp_allocator)
    bt_devices_read(&paired, output, allocator)
    for device in paired {
        append(&bt_read.paired, device.address)
        bt_job_start(.Info, "info", device.address)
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

// The read on the page, which then holds its arena: the paired devices, the connected first,
// then the rest bluez knows.
bt_read_show :: proc() {
    allocator := virtual.arena_allocator(&bt_arenas[bt_arena_reading])
    bt.power = bt_read.power
    bt.devices.items = make([dynamic]ui.Item, allocator)
    bt.found.items = make([dynamic]ui.Item, allocator)
    bt_listed_devices = make([dynamic]Bt_Device, allocator)
    bt_listed_found = make([dynamic]Bt_Device, allocator)
    slice.sort_by(bt_read.info[:], proc(first, second: Bt_Device) -> bool { return first.name < second.name })
    for connected in ([?]bool{true, false}) {
        for device in bt_read.info {
            if device.connected == connected {
                append(&bt.devices.items, ui.Item{device.icon, bt_device_label(device, allocator)})
                append(&bt_listed_devices, device)
            }
        }
    }
    for device in bt_read.known {
        if !slice.contains(bt_read.paired[:], device.address) {
            append(&bt.found.items, ui.Item{nil, device.name})
            append(&bt_listed_found, device)
        }
    }
    bt_arena_reading = 1 - bt_arena_reading
}

// "soundcore AeroFit 2 · connected · 80%"
bt_device_label :: proc(device: Bt_Device, allocator: runtime.Allocator) -> string {
    label := fmt.aprint(device.name, "·", device.connected ? "connected" : "paired", allocator = allocator)
    if percent, found := device.battery.?; found {
        return fmt.aprintf("%s · %d%%", label, percent, allocator = allocator)
    }
    return label
}
