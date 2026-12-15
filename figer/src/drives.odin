// :drives, disks through lsblk and udisksctl, read and judged by libdrives: each disk with what
// is on it. Enter opens a filesystem, mounting it first, and unlocks a LUKS container; Eject
// unmounts, locks, or powers off a removable disk. What polkit asks a password for runs in the
// terminal, where udisksctl asks on its tty.
package figer

import "base:runtime"
import "core:fmt"
import "core:strings"
import libdrives "libs:libdrives/src"
import terminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"

Drives :: struct {
    drives: Rows,
    chosen: string,
}

// What a job of a read is for.
Drives_Part :: enum {
    Devices,
}

drives: Drives
drives_read := Read(Drives_Part){begin = drives_read_begin, take = drives_take, show = drives_show}
drives_report: []libdrives.Device
drives_known: []libdrives.Device  // of the read shown
drives_labels: []string  // each known device's row
drives_listed: [dynamic]int  // the known index of each row
drives_query: string
drives_watch: Watch

@(init)
drives_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"drives", paged(drives_page, &drives, drives_start, drives_fill, drives_act), false})
}

drives_start :: proc(figer: ^Figer) {
    watch_start(figer, &drives_watch, "udisksctl", "monitor")
    read_start(&drives_read)
}

drives_fill :: proc(figer: ^Figer, query: string) {
    if watch_changed(&drives_watch) {
        read_start(&drives_read)
    }
    read_end(figer, &drives_read)
    if query != drives_query {
        // (hole figer-text-copies) query cloned per change; a Text.
        delete(drives_query)
        drives_query = strings.clone(query)
        drives.drives.list.cursor = 0
        drives_filter()
    }
    drives.chosen = ""
    if index, found := drives_under_cursor(); found {
        drives.chosen = libdrives.summary_full(drives_known, index)
    }
}

drives_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        drives_enter(figer, drives_listed[event.row])
    case Press:
        if index, found := drives_under_cursor(); found {
            drives_eject(figer, index)
        }
    }
}

drives_under_cursor :: proc() -> (index: int, found: bool) {
    cursor := drives.drives.list.cursor
    if cursor >= len(drives_listed) {
        return
    }
    return drives_listed[cursor], true
}

drives_enter :: proc(figer: ^Figer, index: int) {
    switch enter in libdrives.enter(drives_known, index) {
    case libdrives.Unlock:
        drives_terminal(figer, "udisksctl unlock -b ", enter.path)
    case libdrives.Mount_Quietly:
        read_change_start(&drives_read, "udisksctl", "mount", "--no-user-interaction", "-b", enter.path)
    case libdrives.Mount_In_Terminal:
        drives_terminal(figer, "udisksctl mount -b ", enter.path)
    case libdrives.Open:
        drives_terminal(figer, "cd ", enter.mount)
    case libdrives.Describe:
        say(figer, enter.text)
    }
}

drives_eject :: proc(figer: ^Figer, index: int) {
    switch eject in libdrives.eject(drives_known, index) {
    case libdrives.Unmount:
        read_change_start(&drives_read, "udisksctl", "unmount", "--no-user-interaction", "-b", eject.path)
    case libdrives.Lock:
        read_change_start(&drives_read, "udisksctl", "lock", "--no-user-interaction", "-b", eject.path)
    case libdrives.Power_Off:
        read_change_start(&drives_read, "udisksctl", "power-off", "--no-user-interaction", "-b", eject.path)
    case libdrives.Refuse:
        say(figer, eject.reason)
    }
}

drives_terminal :: proc(figer: ^Figer, command, path: string) {
    if quoted, ok := terminal.quote(path); ok {
        run(figer, strings.concatenate({command, quoted}, context.temp_allocator))
    } else {
        say(figer, "this path holds a control character, so it cannot be typed in the terminal")
    }
}

drives_read_begin :: proc() {
    drives_report = nil
    read_job_start(&drives_read, .Devices, "lsblk", "-J", "-o", libdrives.COLUMNS)
}

drives_take :: proc(figer: ^Figer, part: Drives_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    devices, problem := libdrives.devices_read(output, read_allocator(&drives_read))
    if problem != nil {
        say(figer, fmt.tprint("lsblk gave no JSON:", problem))
        return
    }
    drives_report = devices
}

drives_show :: proc() {
    drives_known = drives_report
    drives_labels = make([]string, len(drives_known), read_allocator(&drives_read))
    for _, index in drives_known {
        drives_labels[index] = libdrives.label(drives_known, index, read_allocator(&drives_read))
    }
    drives_filter()
}

// With no query, every disk but loop, zram and ram ones. A query shows a disk whole when the disk
// has it, else the disk and its rows that have it.
drives_filter :: proc() {
    clear(&drives.drives.items)
    clear(&drives_listed)
    for disk, index in drives_known {
        if disk.depth != 0 || (drives_query == "" && libdrives.is_virtual(disk)) {
            continue
        }
        whole := drives_has(disk)
        rows := make([dynamic]int, context.temp_allocator)
        append(&rows, index)
        for below in index + 1 ..= index + libdrives.below(drives_known, index) {
            if whole || drives_has(drives_known[below]) {
                append(&rows, below)
            }
        }
        if !whole && len(rows) == 1 {
            continue
        }
        for row in rows {
            append(&drives.drives.items, ui.Item{label = drives_labels[row]})
            append(&drives_listed, row)
        }
    }
}

drives_has :: proc(device: libdrives.Device) -> bool {
    wanted := strings.to_lower(drives_query, context.temp_allocator)
    texts := make([dynamic]string, context.temp_allocator)
    append(&texts, device.name, device.label, device.model)
    append(&texts, ..device.mounts)
    for text in texts {
        if strings.contains(strings.to_lower(text, context.temp_allocator), wanted) {
            return true
        }
    }
    return false
}
