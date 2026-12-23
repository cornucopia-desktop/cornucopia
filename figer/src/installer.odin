// :install, cornucopia system onto a disk, from the live ISO. cornucopia-install does the work and
// makes every check; this home gives it the answers and shows its steps. It leaves itself off the
// disk, so an installed system has no :install.
package figer

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import libdrives "libs:libdrives/src"
import ui "libs:libsc2ui/src"

INSTALLER_PROGRAM :: "/usr/bin/cornucopia-install"
INSTALLER_LOG :: "/run/cornucopia-install.log"
INSTALLER_STEP :: "==> "  // starts a step's line in the log

Installer :: struct {
    targets:                  Rows,
    erases, question, step:   string,
    user, hostname, timezone: Text,
    password, again:          Text,
    confirm:                  Text,  // the target's name, typed to allow the erase
}

// What a job of a read is for.
Installer_Part :: enum {
    Devices,
}

installer: Installer
installer_read := Read(Installer_Part){begin = installer_read_begin, take = installer_take, show = installer_show}
installer_report: []libdrives.Device
installer_known: []libdrives.Device  // of the read shown
installer_listed: [dynamic]int       // the known index of each row
installer_labels: []string           // each row's, unchecked then checked
installer_target: Text               // the chosen row's path; the list's cursor follows the mouse
installer_step: Text
installer_watch: Watch

@(init)
installer_register :: proc "contextless" () {
    context = runtime.default_context()
    if os.exists(INSTALLER_PROGRAM) {
        append(&homes, Home{"install", paged(installer_page, &installer, installer_start, installer_fill, installer_act, watched = true), false})
    }
}

installer_start :: proc(figer: ^Figer) {
    if installer.timezone.length == 0 {
        text_set(&installer.hostname, "cornucopia")
        text_set(&installer.timezone, "UTC")
    }
    watch_start(figer, &installer_watch, "tail", "-n", "1", "-F", INSTALLER_LOG)
    installer_step_read()
    read_start(&installer_read)
}

installer_fill :: proc(figer: ^Figer, query: string) {
    if watch_changed(&installer_watch) {
        installer_step_read()
    }
    read_end(figer, &installer_read)
    installer.step = text_string(&installer_step)
    index, chosen := installer_chosen()
    if !chosen {
        installer.erases = "nothing yet: press enter on a disk or a partition, or double click it"
        installer.question = "choose where to install first"
        return
    }
    target := installer_known[index]
    installer.erases = fmt.tprintf("%s %s, %s  %s", target.depth == 0 ? "everything on" : "only", target.path, target.size, target.model)
    installer.question = fmt.tprintf("to erase %s for good, type %s here:", target.path, target.name)
}

installer_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        text_set(&installer_target, installer_known[installer_listed[event.row]].path)
        installer.confirm = {}
        installer_rows_mark()
    case Press:
        switch event.name {
        case "install":
            installer_begin(figer)
        case "reboot":
            if len(installer_read.changes) > 0 {
                say(figer, "the install is not done")
                return
            }
            read_change_start(&installer_read, power_session_tool(), "reboot")
        }
    }
}

installer_begin :: proc(figer: ^Figer) {
    index, chosen := installer_chosen()
    switch {
    case len(installer_read.changes) > 0:
        say(figer, "the install is running")
        return
    case !chosen:
        say(figer, "choose a disk or a partition first: press enter on it, or double click it")
        return
    case text_string(&installer.password) != text_string(&installer.again):
        say(figer, "the two passwords are not the same")
        return
    case text_string(&installer.confirm) != installer_known[index].name:
        say(figer, installer.question)
        return
    }
    target := installer_known[index]
    job := job_new("sudo", "-n", INSTALLER_PROGRAM, target.path, text_string(&installer.user), text_string(&installer.hostname), text_string(&installer.timezone))
    length := copy(job.input[:], text_string(&installer.password))
    job.input[length] = '\n'
    job.input_length = length + 1
    append(&installer_read.changes, job)
    job_begin(job)
    installer.confirm = {}
}

// The chosen device's known index; none once it is gone.
installer_chosen :: proc() -> (index: int, found: bool) {
    for listed in installer_listed {
        if installer_known[listed].path == text_string(&installer_target) {
            return listed, true
        }
    }
    return
}

installer_step_read :: proc() {
    log, error := os.read_entire_file(INSTALLER_LOG, context.temp_allocator)
    if error != nil {
        return
    }
    if start := strings.last_index(string(log), INSTALLER_STEP); start >= 0 {
        step, _, _ := strings.partition(string(log[start + len(INSTALLER_STEP):]), "\n")
        text_set(&installer_step, step)
    }
}

installer_read_begin :: proc() {
    installer_report = nil
    read_job_start(&installer_read, .Devices, "lsblk", "-J", "-o", libdrives.COLUMNS)
}

installer_take :: proc(figer: ^Figer, part: Installer_Part, output: string, ran: bool) {
    if ran {
        installer_report, _ = libdrives.devices_read(output, read_allocator(&installer_read))
    }
}

// Each disk and its partitions, but for the disk the live system runs from.
installer_show :: proc() {
    installer_known = installer_report
    clear(&installer_listed)
    for device, index in installer_known {
        disk := libdrives.disk_of(installer_known, index)
        installable := device.type == "disk" || device.type == "part"
        if !installable || libdrives.is_virtual(installer_known[disk]) || libdrives.is_system(installer_known, disk) {
            continue
        }
        append(&installer_listed, index)
    }
    installer_labels = make([]string, 2 * len(installer_listed), read_allocator(&installer_read))
    for known, row in installer_listed {
        label := libdrives.label(installer_known, known, context.temp_allocator)
        for box, boxed in ([2]string{"[ ] ", "[x] "}) {
            installer_labels[2 * row + boxed] = strings.concatenate({box, label}, read_allocator(&installer_read))
        }
    }
    installer_rows_mark()
}

// Checks the chosen row's box, and colors every row an install erases.
installer_rows_mark :: proc() {
    chosen, found := installer_chosen()
    last := found ? chosen + libdrives.below(installer_known, chosen) : -1
    clear(&installer.targets.items)
    for known, row in installer_listed {
        boxed := found && known == chosen ? 1 : 0
        erased := found && known >= chosen && known <= last
        append(&installer.targets.items, ui.Item{label = installer_labels[2 * row + boxed], tone = erased ? .Warning : .Plain})
    }
}

text_set :: proc(text: ^Text, value: string) {
    text^ = {}
    text.length = copy(text.buffer[:], value)
}
