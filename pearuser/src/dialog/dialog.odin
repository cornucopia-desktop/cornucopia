// A file dialog asked over kipp: the ask read from kippsrv, the answer published there. pearuser's
// decision 39 has the lines.
package dialog

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import kipp "libs:libkipp/src"

WAIT :: 2 * time.Second  // for kippsrv to hand over the ask's facts
GLOBS2_LIMIT :: 8 * 1024 * 1024  // bytes of one shared-mime-info globs2 read
PATHS_LIMIT :: 4096

Kind :: enum {
    Open,
    Open_Folder,
    Save,
}

KIND_NAMES := [Kind]string {
    .Open        = "open",
    .Open_Folder = "open-folder",
    .Save        = "save",
}

// What an app asked, and the connection the answer goes back on; its will cancels.
Ask :: struct {
    topic:        string,
    kind:         Kind,
    multiple:     bool,
    folder:       Maybe(string),  // where the dialog starts
    name:         string,  // a save's to start with
    title:        Maybe(string),
    parent:       Maybe(string),  // an xdg-foreign v2 handle
    filters:      []Filter,
    filter_shown: Maybe(int),  // into filters
    client:       kipp.Client,
}

Filter :: struct {
    name:  string,
    globs: []string,  // a mime type's among them, from shared-mime-info
}

@(private = "file")
Numbered_Filter :: struct {
    number:  int,
    payload: string,
}

// The ask at topic, from the kippsrv at socket. The connection stays open for the answer.
read :: proc(topic, socket: string) -> (ask: Ask, problem: string, found: bool) {
    if !strings.has_prefix(topic, "filechooser/") || strings.contains_any(topic, "*?[") || !carried(topic) {
        return {}, fmt.tprintf("%q is not a filechooser topic", topic), false
    }
    ask.topic = strings.clone(topic)
    ask.client = kipp.client_make(socket, fmt.tprintf("pearuser_answer_%d", posix.getpid()))
    kipp.will_set(&ask.client, fmt.tprintf("publish\tfilechooser/cancel\ttopic=%s", topic))  // sent on connect
    if !kipp.connect(&ask.client) {
        return {}, "kippsrv is not running", false
    }
    filter_pattern := strings.concatenate({topic, "/filter/*"}, context.temp_allocator)
    filter_prefix := filter_pattern[:len(filter_pattern) - 1]
    kipp.subscribe(&ask.client, topic)
    kipp.subscribe(&ask.client, filter_pattern)
    asked: Maybe(string)
    numbered := make([dynamic]Numbered_Filter, context.temp_allocator)
    started := time.tick_now()
    for syncs := 0; syncs < 2; {
        line, whole := kipp.line_next(&ask.client)
        if !whole {
            left := WAIT - time.tick_since(started)
            waiting := posix.pollfd{fd = ask.client.socket, events = {.IN}}
            if left <= 0 || posix.poll(&waiting, 1, i32(time.duration_milliseconds(left))) <= 0 || !kipp.receive(&ask.client) {
                return {}, "kippsrv sent no whole reply", false
            }
            continue
        }
        message := kipp.parse(line)
        switch message.verb {
        case "sync":
            syncs += 1
        case "retain":
            if message.topic == topic {
                asked = message.payload
            } else if strings.has_prefix(message.topic, filter_prefix) {
                if number, numbered_well := strconv.parse_int(message.topic[len(filter_prefix):], 10); numbered_well {
                    append(&numbered, Numbered_Filter{number, message.payload})
                }
            }
        }
    }
    kipp.unsubscribe(&ask.client, topic)
    kipp.unsubscribe(&ask.client, filter_pattern)
    payload, was_asked := asked.?
    if !was_asked {
        return {}, fmt.tprintf("kippsrv holds no %s", topic), false
    }
    kind_known := false
    for name, kind in KIND_NAMES {
        if name == kipp.value(payload, "kind") {
            ask.kind, kind_known = kind, true
        }
    }
    if !kind_known {
        return {}, fmt.tprintf("%s asks for no kind of dialog pearuser knows", topic), false
    }
    ask.multiple = ask.kind != .Save && kipp.value(payload, "multiple") == "1"
    if folder := kipp.value(payload, "folder"); filepath.is_abs(folder) && os.is_dir(folder) {
        ask.folder = strings.clone(folder)
    }
    if ask.kind == .Save {
        name := filepath.base(kipp.value(payload, "name"))
        ask.name = strings.clone(name == "." || name == "/" ? "" : name)
    }
    slice.sort_by(numbered[:], proc(left, right: Numbered_Filter) -> bool { return left.number < right.number })
    ask.filters = filters_read(numbered[:])
    if len(ask.filters) > 0 {
        ask.filter_shown = 0
    }
    if shown, shown_well := strconv.parse_int(kipp.value(payload, "filter"), 10); shown_well {
        for each, index in numbered {
            if each.number == shown {
                ask.filter_shown = index  // numbers may skip a filter the asker could not carry
            }
        }
    }
    if title := kipp.value(payload, "title"); title != "" {
        ask.title = strings.clone(title)
    }
    if parent := kipp.value(payload, "parent"); parent != "" {
        ask.parent = strings.clone(parent)
    }
    return ask, "", true
}

// A mime type becomes its globs.
@(private = "file")
filters_read :: proc(numbered: []Numbered_Filter) -> []Filter {
    mime_globs := mime_globs_read()
    filters := make([dynamic]Filter)
    for each in numbered {
        globs := make([dynamic]string)
        for glob in strings.fields(kipp.value(each.payload, "globs"), context.temp_allocator) {
            append(&globs, strings.clone(glob))
        }
        for mime in strings.fields(kipp.value(each.payload, "mimes"), context.temp_allocator) {
            for known, known_globs in mime_globs {
                if known == mime || (strings.has_suffix(mime, "/*") && strings.has_prefix(known, mime[:len(mime) - 1])) {
                    for glob in known_globs {
                        append(&globs, strings.clone(glob))
                    }
                }
            }
        }
        name := kipp.value(each.payload, "name")
        append(&filters, Filter{strings.clone(name == "" ? "files" : name), globs[:]})
    }
    return filters[:]
}

// shared-mime-info's globs2 in each data folder: weight:type:glob lines. Temp-allocated.
@(private = "file")
mime_globs_read :: proc() -> map[string][dynamic]string {
    found := make(map[string][dynamic]string, context.temp_allocator)
    folders := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
    if folders == "" {
        folders = "/usr/local/share:/usr/share"
    }
    for folder in strings.split_iterator(&folders, ":") {
        path, _ := filepath.join({folder, "mime", "globs2"}, context.temp_allocator)
        if info, problem := os.stat(path, context.temp_allocator); problem != nil || info.size > GLOBS2_LIMIT {
            continue
        }
        contents, problem := os.read_entire_file(path, context.temp_allocator)
        if problem != nil {
            continue
        }
        rest := string(contents)
        for line in strings.split_lines_iterator(&rest) {
            if strings.has_prefix(line, "#") {
                continue
            }
            fields := strings.split(line, ":", context.temp_allocator)
            if len(fields) < 3 || fields[2] == "" {
                continue
            }
            if fields[1] not_in found {
                found[fields[1]] = make([dynamic]string, context.temp_allocator)
            }
            append(&found[fields[1]], fields[2])
        }
    }
    return found
}

// Whether text can go in a kipp value: no tab, newline or other control character.
carried :: proc(text: string) -> bool {
    for character in transmute([]u8)text {
        if character < 0x20 || character == 0x7f {
            return false
        }
    }
    return true
}

// The shown filter's globs.
globs :: proc(ask: ^Ask) -> Maybe([]string) {
    shown, filtered := ask.filter_shown.?
    if !filtered {
        return nil
    }
    return ask.filters[shown].globs
}

// The next filter is shown, round to the first.
filter_next :: proc(ask: ^Ask) -> (problem: string, moved: bool) {
    shown, filtered := ask.filter_shown.?
    if !filtered {
        return "the dialog has no filters", false
    }
    ask.filter_shown = (shown + 1) % len(ask.filters)
    return "", true
}

// Whether paths answer what was asked. A save's path may be a file that is there; replacing it is
// the caller's to ask.
check :: proc(ask: ^Ask, paths: []string) -> (problem: string, checked: bool) {
    switch {
    case len(paths) == 0:
        return "answer needs a path", false
    case len(paths) > 1 && !ask.multiple:
        return "the dialog takes one path", false
    case len(paths) > PATHS_LIMIT:
        return fmt.tprintf("the dialog takes at most %d paths", PATHS_LIMIT), false
    }
    for path in paths {
        if !filepath.is_abs(path) {
            return fmt.tprintf("%s is not a whole path", path), false
        }
        if !carried(path) || len(path_line(ask, path)) > kipp.LINE_LIMIT {
            return fmt.tprintf("%q cannot go over kipp: a control character, or too long", path), false
        }
        switch ask.kind {
        case .Open:
            if !os.is_file(path) {
                return fmt.tprintf("%s is not a file", path), false
            }
        case .Open_Folder:
            if !os.is_dir(path) {
                return fmt.tprintf("%s is not a folder", path), false
            }
        case .Save:
            if folder := filepath.dir(path); !os.is_dir(folder) {
                return fmt.tprintf("%s is not a folder", folder), false
            }
            if os.is_dir(path) {
                return fmt.tprintf("%s is a folder", path), false
            }
        }
    }
    return "", true
}

// Each path, then the answer that counts them. Checked first.
publish :: proc(ask: ^Ask, paths: []string) -> (problem: string, published: bool) {
    topic := fmt.tprintf("topic=%s", ask.topic)
    for path in paths {
        if !kipp.publish(&ask.client, "filechooser/path", topic, fmt.tprintf("path=%s", path)) {
            return "kippsrv is gone, so the dialog was cancelled", false
        }
    }
    if !kipp.publish(&ask.client, "filechooser/answer", topic, fmt.tprintf("paths=%d", len(paths))) {
        return "kippsrv is gone, so the dialog was cancelled", false
    }
    return "", true
}

// The asker gets the cancel; a lost connection gives it by the will.
cancel :: proc(ask: ^Ask) {
    kipp.publish(&ask.client, "filechooser/cancel", fmt.tprintf("topic=%s", ask.topic))
}

// The path's publish as kippsrv reads it, newline included, to check its length.
@(private = "file")
path_line :: proc(ask: ^Ask, path: string) -> string {
    return fmt.tprintf("publish\tfilechooser/path\ttopic=%s\tpath=%s\n", ask.topic, path)
}
