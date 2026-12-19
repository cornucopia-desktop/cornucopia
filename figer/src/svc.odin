// :svc, system services through dinitctl, as root: dinit's socket is root's alone. Enter on a
// service opens it in place, and it stays open until enter closes it: Running and At boot start,
// stop, enable and disable it, and Log shows its log in the terminal. With no query the list has
// what runs, failed or starts at boot; a query finds any. A change made outside figer shows when
// figer opens again.
package figer

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import terminal "libs:libterminal/src"

// dinit's own defaults, then the boot links; /lib/dinit.d is /usr/lib/dinit.d on a merged /usr.
SVC_FOLDERS :: [?]string{"/etc/dinit.d", "/run/dinit.d", "/usr/local/lib/dinit.d", "/lib/dinit.d", SVC_BOOT_ENABLED, SVC_BOOT_SYSTEM}
SVC_BOOT_ENABLED :: "/etc/dinit.d/boot.d"     // the boot service's, where dinitctl enable links
SVC_BOOT_SYSTEM :: "/usr/lib/dinit.d/boot.d"  // dinit-chimera's system service's; dinitctl changes none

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
    System,   // by a link in SVC_BOOT_SYSTEM
}

// A listed service, and its form.
Svc_Row :: struct {
    listed: Svc_Service,
    form:   Svc_Item,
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
    Files,
}

// What one read took.
Svc_Report :: struct {
    services: [dynamic]Svc_Service,  // the ones dinit has loaded
    files:    map[string]struct{},   // the names of the service files
    boot:     map[string]Svc_Boot,   // by the name of the link
}

svc: Svc
svc_read := Read(Svc_Part){begin = svc_read_begin, take = svc_take, show = svc_show}
svc_report: Svc_Report
svc_known: []Svc_Service           // of the read shown, sorted by name
svc_rows: [dynamic]Svc_Row         // in the order of the outline's items
svc_query: Text

@(init)
svc_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"svc", paged(svc_page, &svc, svc_start, svc_fill, svc_act), true})
}

svc_start :: proc(figer: ^Figer) {
    svc.services.form = svc_item_page.controls
    read_start(&svc_read)
}

svc_fill :: proc(figer: ^Figer, query: string) {
    read_end(figer, &svc_read)
    if query != text_string(&svc_query) {
        svc_query.length = copy(svc_query.buffer[:], query)
        svc.services.cursor = 0
        svc_filter()
    }
}

svc_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        outline_flip(&svc.services, event.row)
    case Item_Change:
        listed, item := svc_rows[event.row].listed, svc_rows[event.row].form
        switch event.name {
        case "running":
            read_change_start_as_root(&svc_read, "dinitctl", "--system", item.running ? "start" : "stop", listed.name)
        case "boot":
            if listed.boot == .System {
                say(figer, "the system starts this at boot; dinitctl cannot turn it off")
                svc_rows[event.row].form.boot = true
                return
            }
            read_change_start_as_root(&svc_read, "dinitctl", "--system", item.boot ? "enable" : "disable", listed.name)
        }
    case Item_Press:
        name := svc_rows[event.row].listed.name
        switch event.name {
        case "restart":
            read_change_start_as_root(&svc_read, "dinitctl", "--system", "restart", name)
        case "log":
            if quoted, ok := terminal.quote(name); ok {
                run(figer, strings.concatenate({"sudo dinitctl --system catlog ", quoted}, context.temp_allocator))
            } else {
                say(figer, "this name holds a control character, so it cannot be typed in the terminal")
            }
        }
    }
}

// (hole svc-backends :tags (figer post-release-feature) :sev gap) svc drives dinit only; on a system run by runit or systemd every read fails.
svc_read_begin :: proc() {
    allocator := read_allocator(&svc_read)
    svc_report = {
        services = make([dynamic]Svc_Service, allocator),
        files    = make(map[string]struct{}, allocator),
        boot     = make(map[string]Svc_Boot, allocator),
    }
    folders := SVC_FOLDERS
    read_job_start_as_root(&svc_read, .List, "dinitctl", "--system", "list")
    read_work_start(&svc_read, .Files, svc_folders_list, ..folders[:])
}

svc_take :: proc(figer: ^Figer, part: Svc_Part, output: string, ran: bool) {
    if !ran {
        return
    }
    allocator := read_allocator(&svc_read)
    text := output
    for line in strings.split_lines_iterator(&text) {
        switch part {
        case .List:
            if service, ok := svc_line_read(line, allocator); ok {
                append(&svc_report.services, service)
            }
        case .Files:
            slash := strings.last_index_byte(line, '/')
            if slash < 0 {
                continue
            }
            name := strings.clone(line[slash + 1:], allocator)
            switch line[:slash] {
            case SVC_BOOT_ENABLED:
                svc_report.boot[name] = .Enabled
            case SVC_BOOT_SYSTEM:
                if name not_in svc_report.boot {
                    svc_report.boot[name] = .System
                }
            case:
                svc_report.files[name] = {}
            }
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
    for service in svc_report.services {
        delete_key(&svc_report.files, service.name)
    }
    for name in svc_report.files {
        append(&svc_report.services, Svc_Service{name = name})
    }
    for &service in svc_report.services {
        service.boot = svc_report.boot[service.name]
        service.label = svc_label(service, allocator)
    }
    slice.sort_by(svc_report.services[:], proc(first, second: Svc_Service) -> bool { return first.name < second.name })
    svc_known = svc_report.services[:]
    svc_filter()
}

// A job's work: the path of each file and link in its folders, one a line. A missing folder has none.
svc_folders_list :: proc(job: ^Job) {
    paths := strings.builder_make(runtime.heap_allocator())
    for folder in job.command {
        entries, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
        for entry in entries {
            if (entry.type == .Regular || entry.type == .Symlink) && !strings.has_prefix(entry.name, ".") {
                strings.write_string(&paths, folder)
                strings.write_byte(&paths, '/')
                strings.write_string(&paths, entry.name)
                strings.write_byte(&paths, '\n')
            }
        }
    }
    job.output = paths.buf[:]
}

// The rows for the query: with none, what runs, failed or starts at boot; else the names with it.
svc_filter :: proc() {
    clear(&svc.services.items)
    svc.services.stale = true
    clear(&svc_rows)
    wanted := strings.to_lower(text_string(&svc_query), context.temp_allocator)
    for service in svc_known {
        shown := wanted == "" ? service.state != .Stopped || service.boot != .Off : strings.contains(strings.to_lower(service.name, context.temp_allocator), wanted)
        if shown {
            append(&svc_rows, Svc_Row{service, {running = service.state == .Started || service.state == .Starting, boot = service.boot != .Off}})
        }
    }
    // after the appends, which can move svc_rows
    for &row in svc_rows {
        append(&svc.services.items, Outline_Item{key = row.listed.name, label = row.listed.label, record = &row.form})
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
    case .System:
        append(&parts, "at boot, by the system")
    }
    return strings.join(parts[:], " · ", allocator)
}
