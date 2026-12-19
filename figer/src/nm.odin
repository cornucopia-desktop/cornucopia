// :nm, networks through NetworkManager's nmcli: the Wi-Fi radio, a scan, the Wi-Fi networks and
// the other connections. Enter takes what is up down and brings a saved or open network up; a new
// secured network joins in the terminal, where `nmcli --ask` asks for its password.
package figer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import terminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"

NM_WIFI :: "802-11-wireless"

Nm :: struct {
    radio:       bool,
    networks:    Rows,  // the one in use first, then by signal
    connections: Rows,  // the saved ones that are not Wi-Fi
}

Nm_Network :: struct {
    ssid:          string,
    security:      Maybe(string),  // none on an open network
    signal:        int,
    active, saved: bool,
}

Nm_Connection :: struct {
    name, type: string,
    device:     Maybe(string),  // the device it is up on
}

// What a job of a read is for.
Nm_Part :: enum {
    Radio,
    Networks,
    Connections,
    Devices,
}

// What one read took.
Nm_Report :: struct {
    radio:        bool,
    networks:     [dynamic]Nm_Network,
    connections:  [dynamic]Nm_Connection,
    wifi_profile: Maybe(string),  // the connection up on a Wi-Fi device; its name need not be the SSID
}

nm: Nm
nm_read := Read(Nm_Part){begin = nm_read_begin, take = nm_take, show = nm_show, watched = true}
nm_report: Nm_Report
nm_watch: Watch
nm_rescan: bool  // the next read waits for a fresh scan; else it takes NetworkManager's list
nm_listed_networks: [dynamic]Nm_Network  // in the order of the lists' rows
nm_listed_connections: [dynamic]Nm_Connection
nm_wifi_profile: Maybe(string)  // of the read shown

@(init)
nm_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"nm", paged(nm_page, &nm, nm_start, nm_fill, nm_act, watched = true), false})
}

nm_start :: proc(figer: ^Figer) {
    watch_start(figer, &nm_watch, "nmcli", "monitor")
    read_start(&nm_read)
}

nm_fill :: proc(figer: ^Figer, query: string) {
    if watch_changed(&nm_watch) {
        read_follow(&nm_read)
    }
    read_end(figer, &nm_read)
}

nm_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Change:
        read_change_start(&nm_read, "nmcli", "radio", "wifi", nm.radio ? "on" : "off")
    case Press:
        nm_rescan = true
        read_start(&nm_read)
        say(figer, "scanning")
    case Pick:
        switch event.name {
        case "networks":
            nm_network_pick(figer, nm_listed_networks[event.row])
        case "connections":
            connection := nm_listed_connections[event.row]
            _, up := connection.device.?
            read_change_start(&nm_read, "nmcli", "connection", up ? "down" : "up", "id", connection.name)
        }
    }
}

nm_network_pick :: proc(figer: ^Figer, network: Nm_Network) {
    _, secured := network.security.?
    if profile, up := nm_wifi_profile.?; up && network.active {
        read_change_start(&nm_read, "nmcli", "connection", "down", "id", profile)
    } else if network.saved {
        read_change_start(&nm_read, "nmcli", "connection", "up", "id", network.ssid)
    } else if !secured {
        read_change_start(&nm_read, "nmcli", "device", "wifi", "connect", network.ssid)
    } else if quoted, ok := terminal.quote(network.ssid); ok {
        run(figer, strings.concatenate({"nmcli --ask device wifi connect ", quoted}, context.temp_allocator))
    } else {
        say(figer, "this SSID holds a control character, so it cannot be typed in the terminal")
    }
}

// (hole nm-iwd :tags (figer post-release-feature) :sev gap) nm drives NetworkManager only; on a system with iwd and no NetworkManager every read fails.
nm_read_begin :: proc() {
    allocator := read_allocator(&nm_read)
    nm_report = {
        networks    = make([dynamic]Nm_Network, allocator),
        connections = make([dynamic]Nm_Connection, allocator),
    }
    read_job_start(&nm_read, .Radio, "nmcli", "radio", "wifi")
    read_job_start(&nm_read, .Networks, "nmcli", "-t", "-f", "IN-USE,SSID,SECURITY,SIGNAL", "device", "wifi", "list", "--rescan", nm_rescan ? "yes" : "no")
    read_job_start(&nm_read, .Connections, "nmcli", "-t", "-f", "NAME,TYPE,DEVICE", "connection", "show")
    read_job_start(&nm_read, .Devices, "nmcli", "-t", "-f", "TYPE,CONNECTION", "device")
    nm_rescan = false
}

nm_take :: proc(figer: ^Figer, part: Nm_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&nm_read)
    text := output
    for line in strings.split_lines_iterator(&text) {
        fields := colon_fields(line)
        switch part {
        case .Radio:
            nm_report.radio = line == "enabled"
        case .Networks:
            if len(fields) == 4 && fields[1] != "" {
                nm_network_add(fields, allocator)
            }
        case .Connections:
            if len(fields) == 3 && fields[1] != "loopback" {
                connection := Nm_Connection{name = strings.clone(fields[0], allocator), type = strings.clone(fields[1], allocator)}
                if fields[2] != "" {
                    connection.device = strings.clone(fields[2], allocator)
                }
                append(&nm_report.connections, connection)
            }
        case .Devices:
            if len(fields) == 2 && fields[0] == "wifi" && fields[1] != "" {
                nm_report.wifi_profile = strings.clone(fields[1], allocator)
            }
        }
    }
}

// One row per SSID, however many access points have it: in use if one is, at the best signal.
nm_network_add :: proc(fields: []string, allocator: runtime.Allocator) {
    signal, _ := strconv.parse_int(fields[3])
    active := fields[0] == "*"
    for &known in nm_report.networks {
        if known.ssid == fields[1] {
            known.active |= active
            known.signal = max(known.signal, signal)
            return
        }
    }
    network := Nm_Network{ssid = strings.clone(fields[1], allocator), signal = signal, active = active}
    if fields[2] != "" {
        network.security = strings.clone(fields[2], allocator)
    }
    append(&nm_report.networks, network)
}

nm_show :: proc() {
    allocator := read_allocator(&nm_read)
    nm.radio = nm_report.radio
    nm_wifi_profile = nm_report.wifi_profile
    nm.networks.items = make([dynamic]ui.Item, allocator)
    nm.connections.items = make([dynamic]ui.Item, allocator)
    nm_listed_networks = make([dynamic]Nm_Network, allocator)
    nm_listed_connections = make([dynamic]Nm_Connection, allocator)
    for &network in nm_report.networks {
        for connection in nm_report.connections {
            network.saved |= connection.type == NM_WIFI && connection.name == network.ssid
        }
    }
    slice.sort_by(nm_report.networks[:], proc(first, second: Nm_Network) -> bool {
        return first.active != second.active ? first.active : first.signal > second.signal
    })
    for network in nm_report.networks {
        append(&nm.networks.items, ui.Item{icon = ui.Icon_Name(nm_signal_icon(network.signal)), label = nm_network_label(network, allocator)})
        append(&nm_listed_networks, network)
    }
    for connection in nm_report.connections {
        if connection.type != NM_WIFI {
            append(&nm.connections.items, ui.Item{label = nm_connection_label(connection, allocator)})
            append(&nm_listed_connections, connection)
        }
    }
}

nm_signal_icon :: proc(signal: int) -> string {
    switch {
    case signal > 75:
        return "network-wireless-signal-excellent-symbolic"
    case signal > 50:
        return "network-wireless-signal-good-symbolic"
    case signal > 25:
        return "network-wireless-signal-ok-symbolic"
    }
    return "network-wireless-signal-weak-symbolic"
}

// "Cafe · 72% · WPA2 · connected"
nm_network_label :: proc(network: Nm_Network, allocator: runtime.Allocator) -> string {
    security, secured := network.security.?
    label := fmt.tprintf("%s · %d%% · %s", network.ssid, network.signal, secured ? security : "open")
    switch {
    case network.active:
        label = strings.concatenate({label, " · connected"}, context.temp_allocator)
    case network.saved:
        label = strings.concatenate({label, " · saved"}, context.temp_allocator)
    }
    return strings.clone(label, allocator)
}

// "Wired connection 1 · 802-3-ethernet · up on enp0s31f6"
nm_connection_label :: proc(connection: Nm_Connection, allocator: runtime.Allocator) -> string {
    if device, up := connection.device.?; up {
        return fmt.aprintf("%s · %s · up on %s", connection.name, connection.type, device, allocator = allocator)
    }
    return fmt.aprintf("%s · %s · down", connection.name, connection.type, allocator = allocator)
}
