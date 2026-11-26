// :svc, system services through dinitctl, as root: dinit's socket is root's alone. Enter on a
// service opens it in place, and it stays open until enter closes it: Running and At boot start,
// stop, enable and disable it, and Log shows its log in the terminal. With no query the list has
// what runs, failed or starts at boot; a query finds any.
package figer

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"

// dinit's own defaults; /lib/dinit.d is /usr/lib/dinit.d on a merged /usr.
SVC_FOLDERS :: [?]string{"/etc/dinit.d", "/run/dinit.d", "/usr/local/lib/dinit.d", "/lib/dinit.d"}
SVC_BOOT_ENABLED :: "/etc/dinit.d/boot.d"     // the boot service's, where dinitctl enable links
SVC_BOOT_DISTRO :: "/usr/lib/dinit.d/boot.d"  // dinit-chimera's system service's

Svc :: struct {
    services: Outline,
}

// An open service's form.
Svc_Item :: struct {
    running: bool,
    boot:    bool,
}

Svc_State :: enum {
    Stopped,
    Starting,
    Started,
    Stopping,
    Failed,
}

Svc_Boot :: enum {
    Off,
    Enabled,  // by a link in SVC_BOOT_ENABLED
    Distro,   // by a link in SVC_BOOT_DISTRO
}

Svc_Service :: struct {
    name:   string,
    state:  Svc_State,
    detail: string,  // "(pid: 812)", "(exit status: 1)"
    boot:   Svc_Boot,
    label:  string,
}

// What a job of a read is for.
Svc_Part :: enum {
    List,
}

svc: Svc
svc_read := Read(Svc_Part){begin = svc_read_begin, take = svc_take, show = svc_show}
svc_report: [dynamic]Svc_Service  // what the read running takes
svc_known: []Svc_Service           // of the read shown, sorted by name
svc_listed: [dynamic]Svc_Service   // in the order of the outline's items
svc_items: [dynamic]Svc_Item       // the listed ones' forms
svc_open: map[string]bool          // by name, so it outlives a read and a query
svc_query: string
svc_read_started: bool

@(init)
svc_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"svc", paged(svc_page, &svc, svc_fill, svc_act)})
}

// (hole svc-outside-change :tags figer :sev polish) svc reads on open and after its own changes; a service that starts or stops otherwise is not shown until figer opens again.
svc_fill :: proc(figer: ^Figer, query: string) {
    if !svc_read_started {
        svc_read_started = true
        svc.services.form = svc_item_page.controls
        read_start(&svc_read)
    }
    read_end(figer, &svc_read)
    if query != svc_query {
        delete(svc_query)
        svc_query = strings.clone(query)
        svc.services.cursor = 0
        svc_filter()
    }
}

svc_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        name := svc_listed[event.row].name
        open := !svc_open[name]
        if name not_in svc_open {
            name = strings.clone(name)
        }
        svc_open[name] = open
        svc.services.items[event.row].open = open
    case Item_Change:
        name := svc_listed[event.row].name
        item := svc_items[event.row]
        switch event.name {
        case "running":
            read_change_start_as_root(&svc_read, "dinitctl", "--system", item.running ? "start" : "stop", name)
        case "boot":
            // (hole svc-distro-boot :tags figer :sev polish) a service the distro starts, linked in /usr/lib/dinit.d/boot.d, cannot be turned off; dinitctl disable takes only /etc/dinit.d/boot.d, and its refusal is all the CL shows.
            read_change_start_as_root(&svc_read, "dinitctl", "--system", item.boot ? "enable" : "disable", name)
        }
    case Item_Press:
        name := svc_listed[event.row].name
        switch event.name {
        case "restart":
            read_change_start_as_root(&svc_read, "dinitctl", "--system", "restart", name)
        case "log":
            if quoted, ok := terminal_quote(name); ok {
                run(figer, strings.concatenate({"sudo dinitctl --system catlog ", quoted}, context.temp_allocator))
            } else {
                say(figer, "this name holds a control character, so it cannot be typed in the terminal")
            }
        }
    }
}

// (hole svc-backends :tags figer :sev gap) svc drives dinit only; on a system run by runit or systemd every read fails.
svc_read_begin :: proc() {
    allocator := read_allocator(&svc_read)
    svc_report = make([dynamic]Svc_Service, allocator)
    read_job_start_as_root(&svc_read, .List, "dinitctl", "--system", "list")
}

svc_take :: proc(figer: ^Figer, part: Svc_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&svc_read)
    text := output
    for line in strings.split_lines_iterator(&text) {
        if service, ok := svc_line_read(line, allocator); ok {
            append(&svc_report, service)
        }
    }
}

// `list`: "[{+}     ] name (pid: 812)". Inside the brackets: a '+' or 's' third when started,
// "<<" or ">>" fifth and sixth while starting or stopping, an 'X' eighth when stopped by a failure.
svc_line_read :: proc(line: string, allocator: runtime.Allocator) -> (service: Svc_Service, ok: bool) {
    if len(line) < 12 || line[0] != '[' || line[9] != ']' {
        return
    }
    name, _, detail := strings.partition(line[11:], " ")
    service = {name = strings.clone(name, allocator), detail = strings.clone(strings.trim_space(detail), allocator)}
    switch {
    case line[4:6] == "<<":
        service.state = .Starting
    case line[4:6] == ">>":
        service.state = .Stopping
    case line[2] == '+' || line[2] == 's':
        service.state = .Started
    case line[7] == 'X':
        service.state = .Failed
    }
    return service, true
}

// Adds the service files dinit has not loaded, as stopped, and each one's boot link.
svc_show :: proc() {
    allocator := read_allocator(&svc_read)
    names := make([dynamic]string, context.temp_allocator)
    for service in svc_report {
        append(&names, service.name)
    }
    for folder in SVC_FOLDERS {
        for name in svc_folder_names(folder) {
            if !slice.contains(names[:], name) {
                append(&names, name)
                append(&svc_report, Svc_Service{name = strings.clone(name, allocator)})
            }
        }
    }
    enabled := svc_folder_names(SVC_BOOT_ENABLED)
    distro := svc_folder_names(SVC_BOOT_DISTRO)
    for &service in svc_report {
        switch {
        case slice.contains(enabled, service.name):
            service.boot = .Enabled
        case slice.contains(distro, service.name):
            service.boot = .Distro
        }
        service.label = svc_label(service, allocator)
    }
    slice.sort_by(svc_report[:], proc(first, second: Svc_Service) -> bool { return first.name < second.name })
    svc_known = svc_report[:]
    svc_filter()
}

// The names of a folder's files and links, until the frame's end; none when it is missing.
svc_folder_names :: proc(folder: string) -> []string {
    names := make([dynamic]string, context.temp_allocator)
    entries, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
    for entry in entries {
        if (entry.type == .Regular || entry.type == .Symlink) && !strings.has_prefix(entry.name, ".") {
            append(&names, entry.name)
        }
    }
    return names[:]
}

// The rows for the query: with none, what runs, failed or starts at boot; else the names with it.
svc_filter :: proc() {
    clear(&svc.services.items)
    clear(&svc_listed)
    clear(&svc_items)
    wanted := strings.to_lower(svc_query, context.temp_allocator)
    for service in svc_known {
        shown := wanted == "" ? service.state != .Stopped || service.boot != .Off : strings.contains(strings.to_lower(service.name, context.temp_allocator), wanted)
        if shown {
            append(&svc_listed, service)
            append(&svc_items, Svc_Item{running = service.state == .Started || service.state == .Starting, boot = service.boot != .Off})
        }
    }
    // after the appends, which can move svc_items
    for service, index in svc_listed {
        append(&svc.services.items, Outline_Item{service.label, svc_open[service.name], &svc_items[index]})
    }
}

// "● NetworkManager · (pid: 812) · at boot"
svc_label :: proc(service: Svc_Service, allocator: runtime.Allocator) -> string {
    marks := [Svc_State]string {
        .Stopped  = "○",
        .Starting = "◐ starting",
        .Started  = "●",
        .Stopping = "◐ stopping",
        .Failed   = "× failed",
    }
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, strings.concatenate({marks[service.state], " ", service.name}, context.temp_allocator))
    if service.detail != "" {
        append(&parts, service.detail)
    }
    switch service.boot {
    case .Off:
    case .Enabled:
        append(&parts, "at boot")
    case .Distro:
        append(&parts, "at boot, by the distro")
    }
    return strings.join(parts[:], " · ", allocator)
}
