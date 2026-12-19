// Drives in places: lsblk read again whenever udisksctl monitor says something changed, judged by
// libdrives as figer's are. What polkit may ask a password for runs in the workspace terminal.
package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import libdrives "libs:libdrives/src"
import libterminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"
import "terminal"
import "host"

Drives :: struct {
    arena:   virtual.Arena,  // the devices'
    devices: []libdrives.Device,
    changed: bool,  // set by the monitor's thread
    reading: Maybe(host.Run),  // lsblk
    doing:   Maybe(host.Run),  // a quiet udisksctl
    opening: Maybe(ui.Path),  // a device's path, opened once a read shows it mounted
    monitor: Maybe(os.Process),  // udisksctl monitor, until drives_stop, which alone waits for it
}

// The first read, and the monitor that asks for each one after.
drives_start :: proc(pearuser: ^Pearuser) {
    drives := &pearuser.drives
    drives.changed = true
    process_read, process_write, pipe_problem := os.pipe()
    if pipe_problem != nil {
        return
    }
    process, problem := os.process_start({command = {"udisksctl", "monitor"}, stdout = process_write})
    os.close(process_write)
    if problem != nil {
        os.close(process_read)
        return
    }
    drives.monitor = process
    thread.create_and_start_with_poly_data2(drives, process_read, proc(drives: ^Drives, process_read: ^os.File) {
        defer os.close(process_read)
        buffer: [4096]u8
        for {
            if _, read_problem := os.read(process_read, buffer[:]); read_problem != nil {
                break
            }
            sync.atomic_store(&drives.changed, true)
            ui.wake()
        }
    }, self_cleanup = true)
}

drives_stop :: proc(pearuser: ^Pearuser) {
    if process, started := pearuser.drives.monitor.?; started {
        _ = os.process_kill(process)
        _, _ = os.process_wait(process)
        pearuser.drives.monitor = nil
    }
}

// Takes finished runs and starts a read when one is due.
drives_take :: proc(pearuser: ^Pearuser) {
    drives := &pearuser.drives
    if run, running := &drives.doing.?; running && host.run_done(run) {
        if run.problem != nil {
            host.say(pearuser, fmt.tprintf("%s does not start: %s", host.run_text(run), os.error_string(run.problem)))
            drives.opening = nil
        } else if run.exit_code != 0 {
            host.say(pearuser, strings.trim_space(string(run.errors)))
            drives.opening = nil
        }
        host.run_free(run)
        drives.doing = nil
    }
    if run, running := &drives.reading.?; running && host.run_done(run) {
        drives_read_take(pearuser, run)
        host.run_free(run)
        drives.reading = nil
    }
    if _, running := drives.reading.?; !running && sync.atomic_exchange(&drives.changed, false) {
        drives_run(&drives.reading, "lsblk", "-J", "-o", libdrives.COLUMNS)
    }
}

@(private = "file")
drives_read_take :: proc(pearuser: ^Pearuser, run: ^host.Run) {
    drives := &pearuser.drives
    if run.problem != nil {
        host.say(pearuser, fmt.tprintf("%s does not start: %s", host.run_text(run), os.error_string(run.problem)))
        return
    }
    if run.exit_code != 0 {
        return
    }
    free_all(virtual.arena_allocator(&drives.arena))
    devices, problem := libdrives.devices_read(string(run.output), virtual.arena_allocator(&drives.arena))
    if problem != nil {
        host.say(pearuser, fmt.tprint("lsblk gave no JSON:", problem))
        drives.devices = nil
        return
    }
    drives.devices = devices
    opening, is_opening := &drives.opening.?
    if !is_opening {
        return
    }
    if index, found := drive_find(drives, ui.path_string(opening)); found {
        if mount, mounted := libdrives.mounted(drives.devices, index); mounted {
            drives.opening = nil
            folder_open(pearuser, mount)
        }
    }
}

// The devices places shows: filesystems and LUKS containers on real disks the system mounts
// nothing from.
drives_shown :: proc(drives: ^Drives) -> []int {
    shown := make([dynamic]int, context.temp_allocator)
    for device, index in drives.devices {
        disk := drives.devices[libdrives.disk_of(drives.devices, index)]
        system := libdrives.is_system(drives.devices, libdrives.disk_of(drives.devices, index))
        if !libdrives.is_virtual(disk) && !system && (libdrives.has_filesystem(device) || device.fstype == "crypto_LUKS") {
            append(&shown, index)
        }
    }
    return shown[:]
}

// "● BACKUP": mounted or not, and its name. Temp-allocated.
drive_label :: proc(drives: ^Drives, index: int) -> string {
    _, mounted := libdrives.mounted(drives.devices, index)
    return fmt.tprintf("%s %s", mounted ? "●" : "○", libdrives.name_of(drives.devices[index]))
}

// Its path, what is on it and where it is mounted, or that it is not. Temp-allocated.
drive_describe :: proc(drives: ^Drives, index: int) -> string {
    described := libdrives.summary_full(drives.devices, index)
    if _, mounted := libdrives.mounted(drives.devices, index); !mounted && libdrives.has_filesystem(drives.devices[index]) {
        return fmt.tprintf("%s  not mounted", described)
    }
    return described
}

// A mount started opens the drive once a read shows it mounted.
drive_enter :: proc(pearuser: ^Pearuser, index: int) {
    drives := &pearuser.drives
    problem: string
    started := true
    switch enter in libdrives.enter(drives.devices, index) {
    case libdrives.Unlock:
        problem, started = drives_in_workspace_terminal(pearuser, "udisksctl unlock -b ", enter.path)
    case libdrives.Mount_Quietly:
        if problem, started = drives_quietly(pearuser, "mount", enter.path); started {
            drives.opening = ui.path_of(enter.path)
        }
    case libdrives.Mount_In_Terminal:
        if problem, started = drives_in_workspace_terminal(pearuser, "udisksctl mount -b ", enter.path); started {
            drives.opening = ui.path_of(enter.path)
        }
    case libdrives.Open:
        folder_open(pearuser, enter.mount)
    case libdrives.Describe:
        host.say(pearuser, enter.text)
    }
    if !started {
        host.say(pearuser, problem)
    }
}

// The device with this path ejected, as libdrives says.
drive_eject :: proc(pearuser: ^Pearuser, path: string) -> (problem: string, ok: bool) {
    drives := &pearuser.drives
    index, found := drive_find(drives, path)
    if !found {
        return fmt.tprintf("no drive %s", path), false
    }
    switch eject in libdrives.eject(drives.devices, index) {
    case libdrives.Unmount:
        return drives_quietly(pearuser, "unmount", eject.path)
    case libdrives.Lock:
        return drives_quietly(pearuser, "lock", eject.path)
    case libdrives.Power_Off:
        return drives_quietly(pearuser, "power-off", eject.path)
    case libdrives.Refuse:
        return eject.reason, false
    }
    return
}

@(private = "file")
drive_find :: proc(drives: ^Drives, path: string) -> (index: int, found: bool) {
    for device, candidate in drives.devices {
        if device.path == path {
            return candidate, true
        }
    }
    return
}

@(private = "file")
drives_in_workspace_terminal :: proc(pearuser: ^Pearuser, command, path: string) -> (problem: string, ok: bool) {
    quoted, quotable := libterminal.quote(path)
    if !quotable {
        return "this path holds a control character, so it cannot be typed in the workspace terminal", false
    }
    if refusal, refused := terminal.run(&pearuser.workspace_terminal, strings.concatenate({command, quoted}, context.temp_allocator)).?; refused {
        return fmt.tprintf("the workspace terminal cannot run it: %s", terminal.REFUSAL_TEXTS[refusal]), false
    }
    pearuser.shown = Workspace_Terminal{}
    return "", true
}

// udisksctl verb on the device, asking nothing. One at a time; a failure once it runs goes to the
// status line.
@(private = "file")
drives_quietly :: proc(pearuser: ^Pearuser, verb, path: string) -> (problem: string, ok: bool) {
    if _, running := pearuser.drives.doing.?; running {
        return "udisksctl is still busy", false
    }
    drives_run(&pearuser.drives.doing, "udisksctl", verb, "--no-user-interaction", "-b", path)
    return "", true
}

@(private = "file")
drives_run :: proc(slot: ^Maybe(host.Run), command: ..string) {
    owned := make([]string, len(command))
    for word, index in command {
        owned[index] = strings.clone(word)
    }
    slot^ = host.Run{}
    host.run_start(&slot.?, host.Program_Work(owned), strings.join(command, " ", context.temp_allocator), "", "/")
}
