package sc2st

import "core:strings"
import kipp "../libkipp"

// Nerd Font glyphs; fig system ships the font.
NETWORK_WIRELESS :: '\U000F0928'
NETWORK_WIRED :: '\U000F0200'
NETWORK_NONE :: '\U000F092D'
AUDIO :: '\U000F057E'
BLUETOOTH_ON :: '\U000F00AF'
BLUETOOTH_OFF :: '\U000F00B2'
BLUETOOTH_CONNECTED :: '\U000F00B1'
TRAY :: '\U000F0140'
BATTERY_CHARGING :: '\U000F0084'
BATTERY_NONE :: '\U000F06A5'  // mains power: no battery
BATTERY_LEVELS := [?]rune{'\U000F008E', '\U000F007A', '\U000F007B', '\U000F007C', '\U000F007D', '\U000F007E', '\U000F007F', '\U000F0080', '\U000F0081', '\U000F0082', '\U000F0079'}

// A :system button's glyph and light, from kippsrv's facts.
system_look :: proc(facts: ^Facts, name: string) -> (icon: rune, lit: bool) {
    switch name {
    case "network":
        return network_look(facts)
    case "audio":
        return AUDIO, false
    case "bluetooth":
        return bluetooth_look(facts)
    case "battery":
        return battery_look(facts)
    case "tray":
        return TRAY, facts_count(facts, "tray") > 0
    }
    return '?', false
}

// Lit while a connection other than loopback is up; wired wins over wireless.
@(private = "file")
network_look :: proc(facts: ^Facts) -> (icon: rune, lit: bool) {
    icon = NETWORK_NONE
    for key, attributes in facts {
        if !strings.has_prefix(key, "net\t") || kipp.attribute(attributes, "state") != "up" {
            continue
        }
        switch kipp.attribute(attributes, "type") {
        case "802-3-ethernet":
            return NETWORK_WIRED, true
        case "802-11-wireless":
            icon, lit = NETWORK_WIRELESS, true
        }
    }
    return
}

// Lit while a device is connected.
@(private = "file")
bluetooth_look :: proc(facts: ^Facts) -> (icon: rune, lit: bool) {
    icon = BLUETOOTH_OFF
    for key, attributes in facts {
        switch {
        case strings.has_prefix(key, "bt\t") && kipp.attribute(attributes, "state") == "connected":
            return BLUETOOTH_CONNECTED, true
        case strings.has_prefix(key, "bt_radio\t") && kipp.attribute(attributes, "state") != "off":
            icon = BLUETOOTH_ON
        }
    }
    return
}

// The first battery's level in tenths, lit while it charges.
@(private = "file")
battery_look :: proc(facts: ^Facts) -> (icon: rune, lit: bool) {
    for key, attributes in facts {
        if !strings.has_prefix(key, "power\tBAT") {
            continue
        }
        if kipp.attribute(attributes, "state") == "charging" {
            return BATTERY_CHARGING, true
        }
        percentage := number(strings.trim_suffix(kipp.attribute(attributes, "percentage"), "%"))
        return BATTERY_LEVELS[clamp((percentage + 5) / 10, 0, 10)], false
    }
    return BATTERY_NONE, false
}

@(private = "file")
facts_count :: proc(facts: ^Facts, kind: string) -> (count: int) {
    for key in facts {
        if strings.has_prefix(key, kind) && strings.has_prefix(key[len(kind):], "\t") {
            count += 1
        }
    }
    return
}
