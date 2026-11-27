// Drives in places: lsblk read again whenever udisksctl monitor says something changed, judged by
// libdrives as figer's are. What polkit may ask a password for runs in t0.
package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import libdrives "../../libdrives/src"
import libterminal "../../libterminal/src"
import ui "../../libsc2ui/src"
import "listing"
import "terminal"

Drives :: struct {
    arena:   virtual.Arena,  // the devices'
    devices: []libdrives.Device,
    changed: bool,  // set by the monitor's thread
    reading: Maybe(^Step_Run),  // lsblk
    doing:   Maybe(^Step_Run),  // a quiet udisksctl
    opening: Maybe(string),  // a device's path, opened once a read shows it mounted
}

// The first read, and the monitor that asks for each one after.
drives_start :: proc(pearuser: ^Pearuser) {
    pearuser.drives.changed = true
    thread.create_and_start_with_poly_data(&pearuser.drives, proc(drives: ^Drives) {
        process_read, process_write := os.pipe() or_else panic("pearuser: no pipe")
        process, problem := os.process_start({command = {"udisksctl", "monitor"}, stdout = process_write})
        os.close(process_write)
        defer os.close(process_read)
        if problem != nil {
            return
        }
        buffer: [4096]u8
        for {
            if _, read_problem := os.read(process_read, buffer[:]); read_problem != nil {
                break
            }
            sync.atomic_store(&drives.changed, true)
            ui.wake()
        }
        _, _ = os.process_wait(process)
    }, self_cleanup = true)
}

// Takes finished runs and starts a read when one is due.
drives_take :: proc(pearuser: ^Pearuser) {
    drives := &pearuser.drives
    if run, running := drives.doing.?; running && step_run_done(run) {
        if run.exit_code != 0 {
            say(pearuser, strings.trim_space(string(run.errors)))
            drives_opening_drop(drives)
        }
        step_run_free(run)
        drives.doing = nil
    }
    if run, running := drives.reading.?; running && step_run_done(run) {
        drives_read_take(pearuser, run)
        step_run_free(run)
        drives.reading = nil
    }
    if _, running := drives.reading.?; !running && sync.atomic_exchange(&drives.changed, false) {
        drives.reading = drives_run(fmt.tprintf("lsblk -J -o %s", libdrives.COLUMNS))
    }
}

@(private = "file")
drives_read_take :: proc(pearuser: ^Pearuser, run: ^Step_Run) {
    drives := &pearuser.drives
    if run.exit_code != 0 {
        return
    }
    free_all(virtual.arena_allocator(&drives.arena))
    devices, problem := libdrives.devices_read(string(run.output), virtual.arena_allocator(&drives.arena))
    if problem != nil {
        say(pearuser, fmt.tprint("lsblk gave no JSON:", problem))
        drives.devices = nil
        return
    }
    drives.devices = devices
    path, opening := drives.opening.?
    if !opening {
        return
    }
    if index, found := drive_find(drives, path); found {
        if mount, mounted := libdrives.mounted(drives.devices, index); mounted {
            drives_opening_drop(drives)
            folder_open(pearuser, mount)
        }
    }
}

// The devices places shows: filesystems and LUKS containers on real disks.
drives_shown :: proc(drives: ^Drives) -> []int {
    shown := make([dynamic]int, context.temp_allocator)
    for device, index in drives.devices {
        disk := drives.devices[libdrives.disk_of(drives.devices, index)]
        if !libdrives.is_virtual(disk) && (libdrives.has_filesystem(device) || device.fstype == "crypto_LUKS") {
            append(&shown, index)
        }
    }
    return shown[:]
}

// "● FIGBOOT": mounted or not, and its name. Temp-allocated.
drive_label :: proc(drives: ^Drives, index: int) -> string {
    _, mounted := libdrives.mounted(drives.devices, index)
    return fmt.tprintf("%s %s", mounted ? "●" : "○", libdrives.name_of(drives.devices[index]))
}

drive_enter :: proc(pearuser: ^Pearuser, index: int) {
    drives := &pearuser.drives
    switch enter in libdrives.enter(drives.devices, index) {
    case libdrives.Unlock:
        drives_in_t0(pearuser, "udisksctl unlock -b ", enter.path)
    case libdrives.Mount_Quietly:
        drives_quietly(pearuser, "udisksctl mount --no-user-interaction -b ", enter.path)
        drives_opening_set(drives, enter.path)
    case libdrives.Mount_In_Terminal:
        drives_in_t0(pearuser, "udisksctl mount -b ", enter.path)
        drives_opening_set(drives, enter.path)
    case libdrives.Open:
        folder_open(pearuser, enter.mount)
    case libdrives.Describe:
        say(pearuser, enter.text)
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
        drives_quietly(pearuser, "udisksctl unmount --no-user-interaction -b ", eject.path)
    case libdrives.Lock:
        drives_quietly(pearuser, "udisksctl lock --no-user-interaction -b ", eject.path)
    case libdrives.Power_Off:
        drives_quietly(pearuser, "udisksctl power-off --no-user-interaction -b ", eject.path)
    case libdrives.Refuse:
        return eject.reason, false
    }
    return "", true
}

// The shown listing goes there, else a tab opens on it.
folder_open :: proc(pearuser: ^Pearuser, folder: string) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            listing.go(shown, folder)
            return
        }
    }
    tab_open(pearuser, folder)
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
drives_in_t0 :: proc(pearuser: ^Pearuser, command, path: string) {
    quoted, quotable := libterminal.quote(path)
    if !quotable {
        say(pearuser, "this path holds a control character, so it cannot be typed in t0")
        return
    }
    if refusal, refused := terminal.run(&pearuser.t0, strings.concatenate({command, quoted}, context.temp_allocator)).?; refused {
        say(pearuser, fmt.tprintf("t0 cannot run it: %s", terminal.REFUSAL_TEXTS[refusal]))
        return
    }
    pearuser.shown = T0{}
}

// One at a time; its failure goes to the status line.
@(private = "file")
drives_quietly :: proc(pearuser: ^Pearuser, command, path: string) {
    if _, running := pearuser.drives.doing.?; running {
        say(pearuser, "udisksctl is still busy")
        return
    }
    quoted, quotable := libterminal.quote(path)
    if !quotable {
        say(pearuser, "this path holds a control character")
        return
    }
    pearuser.drives.doing = drives_run(strings.concatenate({command, quoted}, context.temp_allocator))
}

@(private = "file")
drives_run :: proc(command: string) -> ^Step_Run {
    run := new_clone(Step_Run{work = Shell_Work(strings.clone(command)), text = strings.clone(command), input = strings.clone(""), folder = strings.clone("/")})
    step_run_start(run)
    return run
}

@(private = "file")
drives_opening_set :: proc(drives: ^Drives, path: string) {
    drives_opening_drop(drives)
    drives.opening = strings.clone(path)
}

@(private = "file")
drives_opening_drop :: proc(drives: ^Drives) {
    if path, opening := drives.opening.?; opening {
        delete(path)
    }
    drives.opening = nil
}
