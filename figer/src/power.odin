// :power, the battery through upower, the profile through powerprofilesctl, and the session:
// lock, suspend, reboot and power off, the last two on a second press in a row.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import ui "../../libsc2ui/src"

POWER_DISPLAY_DEVICE :: "/org/freedesktop/UPower/devices/DisplayDevice"

Power :: struct {
    battery: string,
    profile: Cycle,
}

power: Power
power_read_done: bool
power_watch: Watch
power_armed: Maybe(string)  // the button whose next press does it
power_arena: virtual.Arena  // what the last read holds; the next frees it

@(init)
power_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"power", paged(power_page, &power, power_fill, power_act)})
}

power_fill :: proc(figer: ^Figer, query: string) {
    watch_start(figer, &power_watch, "dbus-monitor", "--system", "type='signal',sender='org.freedesktop.UPower'", "type='signal',sender='net.hadess.PowerProfiles'")
    if !power_read_done || watch_changed(&power_watch) {
        power_read(figer)
        power_read_done = true
    }
}

power_act :: proc(figer: ^Figer, event: Event) {
    armed := power_armed
    power_armed = nil
    #partial switch event in event {
    case Change:
        command_run(figer, "powerprofilesctl", "set", power.profile.choices[power.profile.chosen])
        power_read(figer)
    case Press:
        switch event.name {
        case "lock":
            ui.shell_detach("swaylock")
            ui.quit(figer)
        case "suspend":
            command_run(figer, power_session_tool(), "suspend")
        case "reboot", "poweroff":
            if held, ok := armed.?; !ok || held != event.name {
                power_armed = event.name
                say(figer, fmt.tprint("press again to", event.name))
                return
            }
            command_run(figer, power_session_tool(), event.name)
        }
    case Pick:
    }
}

// systemd boots with /run/systemd/system; elsewhere elogind's loginctl has the verbs.
power_session_tool :: proc() -> string {
    return os.exists("/run/systemd/system") ? "systemctl" : "loginctl"
}

// Reads the battery and the profiles into power anew.
power_read :: proc(figer: ^Figer) {
    virtual.arena_free_all(&power_arena)
    allocator := virtual.arena_allocator(&power_arena)
    power.battery = "not read"
    power.profile = {choices = make([dynamic]string, allocator)}
    if output, ran := command_run(figer, "upower", "-i", POWER_DISPLAY_DEVICE); ran {
        power.battery = power_battery(string(output), allocator)
    }
    if output, ran := command_run(figer, "powerprofilesctl", "list"); ran {
        power_profiles_fill(&power.profile, string(output), allocator)
    }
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
