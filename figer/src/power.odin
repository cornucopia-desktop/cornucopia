// :power, the battery through upower, the profile through powerprofilesctl, and the session:
// lock, suspend, reboot and power off, the last two on a second press in a row.
package figer

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"

POWER_DISPLAY_DEVICE :: "/org/freedesktop/UPower/devices/DisplayDevice"

Power :: struct {
    battery: string,
    profile: Cycle,
}

// What a job of a read is for.
Power_Part :: enum {
    Battery,
    Profiles,
}

power: Power
power_read := Read(Power_Part){begin = power_read_begin, take = power_take, show = power_show, watched = true}
power_report: Power  // what one read took
power_watch: Watch
power_armed: Maybe(string)  // the button whose next press does it

@(init)
power_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"power", paged(power_page, &power, power_start, power_fill, power_act, watched = true), false})
}

power_start :: proc(figer: ^Figer) {
    watch_start(figer, &power_watch, "dbus-monitor", "--system", "type='signal',sender='org.freedesktop.UPower'", "type='signal',sender='net.hadess.PowerProfiles'")
    read_start(&power_read)
}

power_fill :: proc(figer: ^Figer, query: string) {
    if watch_changed(&power_watch) {
        read_follow(&power_read)
    }
    read_end(figer, &power_read)
}

power_act :: proc(figer: ^Figer, event: Event) {
    armed := power_armed
    power_armed = nil
    #partial switch event in event {
    case Change:
        read_change_start(&power_read, "powerprofilesctl", "set", power.profile.choices[power.profile.chosen])
    case Press:
        switch event.name {
        case "lock":
            ui.program_detach({"oranger", "--lock"})
            ui.quit(figer)
        case "suspend":
            read_change_start(&power_read, power_session_tool(), "suspend")
        case "reboot", "poweroff":
            if held, ok := armed.?; !ok || held != event.name {
                power_armed = event.name
                say(figer, fmt.tprint("press again to", event.name))
                return
            }
            // (hole figer-reboot-powers-off :tags (figer distro) :sev gap) Reboot turns the machine off and it never starts again (seen on a ThinkPad T480s); the cause is not known. The path is loginctl reboot, elogind, /usr/bin/reboot, dinit-shutdown.
            read_change_start(&power_read, power_session_tool(), event.name)
        }
    }
}

// systemd boots with /run/systemd/system; elsewhere elogind's loginctl has the verbs.
power_session_tool :: proc() -> string {
    return os.exists("/run/systemd/system") ? "systemctl" : "loginctl"
}

power_read_begin :: proc() {
    power_report = {battery = "not read", profile = {choices = make([dynamic]string, read_allocator(&power_read))}}
    read_job_start(&power_read, .Battery, "upower", "-i", POWER_DISPLAY_DEVICE)
    read_job_start(&power_read, .Profiles, "powerprofilesctl", "list")
}

power_take :: proc(figer: ^Figer, part: Power_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&power_read)
    switch part {
    case .Battery:
        power_report.battery = power_battery(output, allocator)
    case .Profiles:
        power_profiles_fill(&power_report.profile, output, allocator)
    }
}

power_show :: proc() {
    power = power_report
}

// "81.4%, discharging, 4.4 hours left", or "none" when the display device is no power supply.
power_battery :: proc(output: string, allocator: runtime.Allocator) -> string {
    if supply, _ := field_value(output, "power supply"); supply != "yes" {
        return "none"
    }
    percent, _ := field_value(output, "percentage")
    state, _ := field_value(output, "state")
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, percent, state)
    left, found := field_value(output, "time to empty")
    if !found {
        left, found = field_value(output, "time to full")
    }
    if found {
        append(&parts, strings.concatenate({left, " left"}, context.temp_allocator))
    }
    return strings.join(parts[:], ", ", allocator)
}

// powerprofilesctl list: a "  name:" line per profile, "* " in place of the spaces on the active
// one, its details indented under it.
power_profiles_fill :: proc(cycle: ^Cycle, output: string, allocator: runtime.Allocator) {
    text := output
    for line in strings.split_lines_iterator(&text) {
        active := strings.has_prefix(line, "* ")
        if !strings.has_suffix(line, ":") || !(active || strings.has_prefix(line, "  ")) {
            continue
        }
        name := line[2:len(line) - 1]
        if len(strings.trim_left_space(name)) != len(name) {
            continue
        }
        if active {
            cycle.chosen = len(cycle.choices)
        }
        append(&cycle.choices, strings.clone(name, allocator))
    }
}
