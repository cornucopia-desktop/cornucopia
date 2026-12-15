// (hole memory-map) this part not mapped yet.
// Disks as `lsblk -J` gives them, for figer and pearuser: each disk with what is on it, how to
// show one, and what entering or ejecting one does. Running lsblk and udisksctl is each
// program's own.
package drives

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

// What entering a device does, and what ejecting it does; each program runs these its own way.
// What polkit may ask a password for runs in a terminal, where udisksctl asks on its tty.
Enter :: union #no_nil {
    Unlock,
    Mount_Quietly,
    Mount_In_Terminal,
    Open,
    Describe,
}

Eject :: union #no_nil {
    Unmount,
    Lock,
    Power_Off,
    Refuse,
}

Unlock :: struct {
    path: string,  // in a terminal
}

Mount_Quietly :: struct {
    path: string,  // udisksctl --no-user-interaction: a removable disk's
}

Mount_In_Terminal :: struct {
    path: string,
}

Open :: struct {
    mount: string,
}

// Nothing to do on it; what it is.
Describe :: struct {
    text: string,
}

Unmount :: struct {
    path: string,
}

Lock :: struct {
    path: string,
}

Power_Off :: struct {
    path: string,  // the disk's
}

Refuse :: struct {
    reason: string,
}

// lsblk -J -o COLUMNS
COLUMNS :: "NAME,PATH,TYPE,RM,HOTPLUG,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS,FSUSE%"

// One device of `lsblk -J`.
Read :: struct {
    name, path, type, size, fstype, label, model: string,
    rm, hotplug: bool,
    mountpoints: []string,
    used:        string `json:"fsuse%"`,
    children:    []Read,
}

// A device, in lsblk's tree order: each follows its parent.
Device :: struct {
    using read: Read,
    depth:      int,  // 0 for a disk, 1 for its partitions, 2 for a partition's mapper
    mounts:     []string,
    removable:  bool,  // a USB disk is hotplug, not rm
}

// lsblk's JSON, flattened.
devices_read :: proc(output: string, allocator: runtime.Allocator) -> (devices: []Device, problem: json.Unmarshal_Error) {
    taken: struct {
        blockdevices: []Read,
    }
    json.unmarshal(transmute([]byte)output, &taken, allocator = allocator) or_return
    flattened := make([dynamic]Device, allocator)
    for device in taken.blockdevices {
        flatten(&flattened, device, 0, allocator)
    }
    return flattened[:], nil
}

// lsblk gives an unmounted device one null mount point on some versions, none on others.
@(private = "file")
flatten :: proc(devices: ^[dynamic]Device, device: Read, depth: int, allocator: runtime.Allocator) {
    mounts := make([dynamic]string, allocator)
    for mount in device.mountpoints {
        if mount != "" {
            append(&mounts, mount)
        }
    }
    append(devices, Device{read = device, depth = depth, mounts = mounts[:], removable = device.rm || device.hotplug})
    for child in device.children {
        flatten(devices, child, depth + 1, allocator)
    }
}

// A loop, zram or ram disk: shown only when asked for.
is_virtual :: proc(disk: Device) -> bool {
    return disk.type == "loop" || strings.has_prefix(disk.name, "zram") || strings.has_prefix(disk.name, "ram")
}

// How many rows after index sit deeper: what is on it.
below :: proc(devices: []Device, index: int) -> int {
    count := 0
    for next := index + 1; next < len(devices) && devices[next].depth > devices[index].depth; next += 1 {
        count += 1
    }
    return count
}

// The disk row index is on.
disk_of :: proc(devices: []Device, index: int) -> int {
    disk := index
    for disk > 0 && devices[disk].depth > 0 {
        disk -= 1
    }
    return disk
}

// The shortest mount on index or on the first thing under it that has one.
mounted :: proc(devices: []Device, index: int) -> (mount: string, found: bool) {
    for row in index ..= index + below(devices, index) {
        if len(devices[row].mounts) > 0 {
            return shortest(devices[row].mounts), true
        }
    }
    return
}

@(private = "file")
shortest :: proc(mounts: []string) -> string {
    found := mounts[0]
    for mount in mounts {
        if len(mount) < len(found) {
            found = mount
        }
    }
    return found
}

// Where udisks mounts for a user.
is_user_mount :: proc(mount: string) -> bool {
    return strings.has_prefix(mount, "/run/media/") || strings.has_prefix(mount, "/media/")
}

// Whether anything on the disk at index is mounted where the system mounts, as / or /boot are.
is_system :: proc(devices: []Device, disk: int) -> bool {
    for row in disk ..= disk + below(devices, disk) {
        for mount in devices[row].mounts {
            if !is_user_mount(mount) {
                return true
            }
        }
    }
    return false
}

has_filesystem :: proc(device: Device) -> bool {
    return device.fstype != "" && device.fstype != "swap" && device.fstype != "crypto_LUKS" && !strings.has_suffix(device.fstype, "_member")
}

// A partition's label, else its name; a disk's name.
name_of :: proc(device: Device) -> string {
    return device.depth > 0 && device.label != "" ? device.label : device.name
}

// "  ● SSS-Core · ext4  931.5G  /run/media/me/SSS-Core  37% used"
label :: proc(devices: []Device, index: int, allocator: runtime.Allocator) -> string {
    device := devices[index]
    mark := "◆"
    if device.depth > 0 {
        mark = len(device.mounts) > 0 ? "●" : "○"
    }
    indent := strings.repeat("  ", device.depth, context.temp_allocator)
    return fmt.aprintf("%s%s %s · %s", indent, mark, name_of(device), summary(devices, index), allocator = allocator)
}

// `ext4  931.5G  /run/media/me/disk +1  37% used`: the shortest mount, and how many more.
// Temp-allocated.
summary :: proc(devices: []Device, index: int) -> string {
    mounts := devices[index].mounts
    if len(mounts) == 0 {
        return join(summary_parts(devices, index, mounts)[:])
    }
    more := len(mounts) > 1 ? fmt.tprintf(" +%d", len(mounts) - 1) : ""
    return join(summary_parts(devices, index, {strings.concatenate({shortest(mounts), more}, context.temp_allocator)})[:])
}

// The path, then the summary with every mount. Temp-allocated.
summary_full :: proc(devices: []Device, index: int) -> string {
    parts := summary_parts(devices, index, devices[index].mounts)
    inject_at(&parts, 0, devices[index].path)
    return join(parts[:])
}

@(private = "file")
summary_parts :: proc(devices: []Device, index: int, mounts: []string) -> [dynamic]string {
    device := devices[index]
    parts := make([dynamic]string, context.temp_allocator)
    switch {
    case device.depth == 0 && device.fstype == "":
        append(&parts, device.size, device.model)
        if device.removable {
            append(&parts, "removable")
        }
    case device.fstype == "crypto_LUKS":
        append(&parts, "LUKS", device.size, below(devices, index) == 0 ? "locked" : "open")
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
@(private = "file")
join :: proc(parts: []string) -> string {
    kept := make([dynamic]string, context.temp_allocator)
    for part in parts {
        if part != "" {
            append(&kept, part)
        }
    }
    return strings.join(kept[:], "  ", context.temp_allocator)
}

// A locked LUKS unlocks; a filesystem opens, mounted first if it is not. Temp-allocated.
enter :: proc(devices: []Device, index: int) -> Enter {
    device := devices[index]
    mount, has_mount := mounted(devices, index)
    switch {
    case device.fstype == "crypto_LUKS" && below(devices, index) == 0:
        return Unlock{device.path}
    case has_mount && (has_filesystem(device) || device.fstype == "crypto_LUKS"):
        return Open{mount}
    case !has_filesystem(device):
        return Describe{summary_full(devices, index)}
    case devices[disk_of(devices, index)].removable:
        return Mount_Quietly{device.path}
    }
    return Mount_In_Terminal{device.path}
}

// A mounted filesystem unmounts, unless the system mounted it; an open LUKS locks once nothing
// on it is mounted; else a removable disk with nothing mounted powers off. Temp-allocated.
eject :: proc(devices: []Device, index: int) -> Eject {
    device := devices[index]
    switch {
    case has_filesystem(device) && len(device.mounts) > 0:
        for mount in device.mounts {
            if !is_user_mount(mount) {
                return Refuse{fmt.tprint(mount, "is a system mount: not unmounting it")}
            }
        }
        return Unmount{device.path}
    case device.fstype == "crypto_LUKS" && below(devices, index) > 0:
        if mount, has_mount := mounted(devices, index); has_mount {
            return Refuse{fmt.tprint("unmount", mount, "first")}
        }
        return Lock{device.path}
    }
    disk := disk_of(devices, index)
    if !devices[disk].removable {
        return Refuse{fmt.tprint(devices[disk].name, "is not removable")}
    }
    if mount, has_mount := mounted(devices, disk); has_mount {
        return Refuse{fmt.tprint("unmount", mount, "first")}
    }
    return Power_Off{devices[disk].path}
}
