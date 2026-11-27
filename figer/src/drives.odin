// :drives, disks through lsblk and udisksctl: each disk with what is on it. Enter mounts or
// unmounts a filesystem and unlocks or locks a LUKS container; Eject powers off the removable disk
// under the list's cursor. What polkit asks a password for runs in the terminal, where udisksctl
// asks on its tty: a mount on a fixed disk, and every unlock.
package figer

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import terminal "../../libterminal/src"
import ui "../../libsc2ui/src"

DRIVES_COLUMNS :: "NAME,PATH,TYPE,RM,HOTPLUG,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS,FSUSE%"

Drives :: struct {
    drives: Rows,
    chosen: string,
}

// One device of `lsblk -J`.
Drives_Read :: struct {
    name, path, type, size, fstype, label, model: string,
    rm, hotplug: bool,
    mountpoints: []string,
    used:        string `json:"fsuse%"`,
    children:    []Drives_Read,
}

// A device, in lsblk's tree order: each follows its parent.
Drives_Device :: struct {
    using read: Drives_Read,
    depth:      int,  // 0 for a disk, 1 for its partitions, 2 for a partition's mapper
    mounts:     []string,
    removable:  bool,  // a USB disk is hotplug, not rm
    label_shown: string,
}

// What a job of a read is for.
Drives_Part :: enum {
    Devices,
}

drives: Drives
drives_read := Read(Drives_Part){begin = drives_read_begin, take = drives_take, show = drives_show}
drives_report: [dynamic]Drives_Device
drives_known: []Drives_Device  // of the read shown
drives_listed: [dynamic]int    // the known index of each row
drives_query: string
drives_watch: Watch

@(init)
drives_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"drives", paged(drives_page, &drives, drives_start, drives_fill, drives_act)})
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
        delete(drives_query)
        drives_query = strings.clone(query)
        drives.drives.list.cursor = 0
        drives_filter()
    }
    drives.chosen = ""
    if index, found := drives_under_cursor(); found {
        drives.chosen = drives_summary_full(index)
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
    device := drives_known[index]
    mounted, has_mount := drives_mounted(index)
    switch {
    case device.fstype == "crypto_LUKS" && drives_below(index) == 0:
        drives_terminal(figer, "udisksctl unlock -b ", device.path)
    case device.fstype == "crypto_LUKS":
        if has_mount {
            say(figer, fmt.tprint("unmount", mounted, "first"))
            return
        }
        read_change_start(&drives_read, "udisksctl", "lock", "--no-user-interaction", "-b", device.path)
    case !drives_has_filesystem(device):
        say(figer, drives_summary_full(index))
    case len(device.mounts) > 0:
        for mount in device.mounts {
            if !strings.has_prefix(mount, "/run/media/") && !strings.has_prefix(mount, "/media/") {
                say(figer, fmt.tprint(mount, "is a system mount: not unmounting it"))
                return
            }
        }
        read_change_start(&drives_read, "udisksctl", "unmount", "--no-user-interaction", "-b", device.path)
    case drives_known[drives_disk(index)].removable:
        read_change_start(&drives_read, "udisksctl", "mount", "--no-user-interaction", "-b", device.path)
    case:
        drives_terminal(figer, "udisksctl mount -b ", device.path)
    }
}

// Powers off a removable disk with nothing mounted.
drives_eject :: proc(figer: ^Figer, index: int) {
    disk := drives_disk(index)
    if !drives_known[disk].removable {
        say(figer, fmt.tprint(drives_known[disk].name, "is not removable"))
        return
    }
    if mounted, has_mount := drives_mounted(disk); has_mount {
        say(figer, fmt.tprint("unmount", mounted, "first"))
        return
    }
    read_change_start(&drives_read, "udisksctl", "power-off", "--no-user-interaction", "-b", drives_known[disk].path)
}

drives_terminal :: proc(figer: ^Figer, command, path: string) {
    if quoted, ok := terminal.quote(path); ok {
        run(figer, strings.concatenate({command, quoted}, context.temp_allocator))
    } else {
        say(figer, "this path holds a control character, so it cannot be typed in the terminal")
    }
}

drives_read_begin :: proc() {
    drives_report = make([dynamic]Drives_Device, read_allocator(&drives_read))
    read_job_start(&drives_read, .Devices, "lsblk", "-J", "-o", DRIVES_COLUMNS)
}

drives_take :: proc(figer: ^Figer, part: Drives_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&drives_read)
    taken: struct {
        blockdevices: []Drives_Read,
    }
    if error := json.unmarshal(transmute([]byte)output, &taken, allocator = allocator); error != nil {
        say(figer, fmt.tprint("lsblk gave no JSON:", error))
        return
    }
    for device in taken.blockdevices {
        drives_flatten(device, 0, allocator)
    }
}

// lsblk gives an unmounted device one null mount point on some versions, none on others.
drives_flatten :: proc(device: Drives_Read, depth: int, allocator: runtime.Allocator) {
    mounts := make([dynamic]string, allocator)
    for mount in device.mountpoints {
        if mount != "" {
            append(&mounts, mount)
        }
    }
    append(&drives_report, Drives_Device{read = device, depth = depth, mounts = mounts[:], removable = device.rm || device.hotplug})
    for child in device.children {
        drives_flatten(child, depth + 1, allocator)
    }
}

drives_show :: proc() {
    drives_known = drives_report[:]
    for &device, index in drives_known {
        device.label_shown = drives_label(index, read_allocator(&drives_read))
    }
    drives_filter()
}

// With no query, every disk but loop, zram and ram ones. A query shows a disk whole when the disk
// has it, else the disk and its rows that have it.
drives_filter :: proc() {
    clear(&drives.drives.items)
    clear(&drives_listed)
    for disk, index in drives_known {
        if disk.depth != 0 {
            continue
        }
        if drives_query == "" && (disk.type == "loop" || strings.has_prefix(disk.name, "zram") || strings.has_prefix(disk.name, "ram")) {
            continue
        }
        whole := drives_has(disk)
        rows := make([dynamic]int, context.temp_allocator)
        append(&rows, index)
        for below in index + 1 ..= index + drives_below(index) {
            if whole || drives_has(drives_known[below]) {
                append(&rows, below)
            }
        }
        if !whole && len(rows) == 1 {
            continue
        }
        for row in rows {
            append(&drives.drives.items, ui.Item{nil, drives_known[row].label_shown})
            append(&drives_listed, row)
        }
    }
}

drives_has :: proc(device: Drives_Device) -> bool {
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

// How many rows after index sit deeper: what is on it.
drives_below :: proc(index: int) -> int {
    count := 0
    for next := index + 1; next < len(drives_known) && drives_known[next].depth > drives_known[index].depth; next += 1 {
        count += 1
    }
    return count
}

// The disk row index is on.
drives_disk :: proc(index: int) -> int {
    disk := index
    for disk > 0 && drives_known[disk].depth > 0 {
        disk -= 1
    }
    return disk
}

// A mount on index or on anything under it.
drives_mounted :: proc(index: int) -> (mount: string, found: bool) {
    for row in index ..= index + drives_below(index) {
        if len(drives_known[row].mounts) > 0 {
            return drives_known[row].mounts[0], true
        }
    }
    return
}

drives_has_filesystem :: proc(device: Drives_Device) -> bool {
    return device.fstype != "" && device.fstype != "swap" && device.fstype != "crypto_LUKS" && !strings.has_suffix(device.fstype, "_member")
}

// "  ● SSS-Core · ext4  931.5G  /run/media/me/SSS-Core  37% used"
drives_label :: proc(index: int, allocator: runtime.Allocator) -> string {
    device := drives_known[index]
    mark := "◆"
    if device.depth > 0 {
        mark = len(device.mounts) > 0 ? "●" : "○"
    }
    name := device.depth > 0 && device.label != "" ? device.label : device.name
    indent := strings.repeat("  ", device.depth, context.temp_allocator)
    return fmt.aprintf("%s%s %s · %s", indent, mark, name, drives_summary(index), allocator = allocator)
}

// `ext4  931.5G  /run/media/me/disk +1  37% used`: the shortest mount, and how many more.
drives_summary :: proc(index: int) -> string {
    mounts := drives_known[index].mounts
    if len(mounts) == 0 {
        return drives_join(drives_summary_parts(index, mounts)[:])
    }
    shortest := mounts[0]
    for mount in mounts {
        if len(mount) < len(shortest) {
            shortest = mount
        }
    }
    more := len(mounts) > 1 ? fmt.tprintf(" +%d", len(mounts) - 1) : ""
    return drives_join(drives_summary_parts(index, {strings.concatenate({shortest, more}, context.temp_allocator)})[:])
}

// The path, then the summary with every mount.
drives_summary_full :: proc(index: int) -> string {
    parts := drives_summary_parts(index, drives_known[index].mounts)
    inject_at(&parts, 0, drives_known[index].path)
    return drives_join(parts[:])
}

drives_summary_parts :: proc(index: int, mounts: []string) -> [dynamic]string {
    device := drives_known[index]
    parts := make([dynamic]string, context.temp_allocator)
    switch {
    case device.depth == 0 && device.fstype == "":
        append(&parts, device.size, device.model)
        if device.removable {
            append(&parts, "removable")
        }
    case device.fstype == "crypto_LUKS":
        append(&parts, "LUKS", device.size, drives_below(index) == 0 ? "locked" : "open")
    case:
        append(&parts, device.fstype, device.size)
        append(&parts, ..mounts)
        if device.used != "" {
            append(&parts, strings.concatenate({device.used, " used"}, context.temp_allocator))
        }
    }
    return parts
}

// The parts that are not empty, two spaces apart.
drives_join :: proc(parts: []string) -> string {
    kept := make([dynamic]string, context.temp_allocator)
    for part in parts {
        if part != "" {
            append(&kept, part)
        }
    }
    return strings.join(kept[:], "  ", context.temp_allocator)
}
