// :defaults, the apps that open each kind of file, through xdg-mime. A row is a category of MIME
// types set together, and shows the first one's app; stepping it sets every type of the category to
// the next app whose desktop entry lists any of them. One set runs at a time, since two xdg-mime
// runs at once lose each other's lines of mimeapps.list; a row stepped meanwhile sets its last pick.
package figer

import "base:runtime"
import "core:slice"
import "core:strings"

Defaults :: struct {
    browser, mail, files, text, pdf, images, video, audio: Cycle,
}

Defaults_Category :: enum {
    Browser,
    Mail,
    Files,
    Text,
    Pdf,
    Images,
    Video,
    Audio,
}

DEFAULTS_TYPES := [Defaults_Category][]string {
    .Browser = {"x-scheme-handler/http", "x-scheme-handler/https", "text/html"},
    .Mail    = {"x-scheme-handler/mailto"},
    .Files   = {"inode/directory"},
    .Text    = {"text/plain"},
    .Pdf     = {"application/pdf"},
    .Images  = {"image/png", "image/jpeg", "image/gif", "image/webp"},
    .Video   = {"video/mp4", "video/x-matroska", "video/webm"},
    .Audio   = {"audio/mpeg", "audio/flac", "audio/ogg"},
}

// Each category's row: its name in defaults.page and its field.
DEFAULTS_NAMES := [Defaults_Category]string {
    .Browser = "browser",
    .Mail    = "mail",
    .Files   = "files",
    .Text    = "text",
    .Pdf     = "pdf",
    .Images  = "images",
    .Video   = "video",
    .Audio   = "audio",
}
DEFAULTS_CYCLES := [Defaults_Category]^Cycle {
    .Browser = &defaults.browser,
    .Mail    = &defaults.mail,
    .Files   = &defaults.files,
    .Text    = &defaults.text,
    .Pdf     = &defaults.pdf,
    .Images  = &defaults.images,
    .Video   = &defaults.video,
    .Audio   = &defaults.audio,
}

defaults: Defaults
defaults_read := Read(Defaults_Category){begin = defaults_read_begin, take = defaults_take, show = defaults_show}
defaults_report: [Defaults_Category]Maybe(string)  // the desktop id set, of the read running
defaults_choices: [Defaults_Category][dynamic]Maybe(string)  // the desktop id of each choice; nil for "not set"
defaults_waiting: [Defaults_Category]Maybe(string)  // a row's pick while another set runs
defaults_picked: [Defaults_Category]Maybe(string)   // a row's last pick, shown until a read after its set
defaults_read_started: bool

@(init)
defaults_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"defaults", paged(defaults_page, &defaults, defaults_fill, defaults_act)})
}

defaults_fill :: proc(figer: ^Figer, query: string) {
    if !defaults_read_started {
        defaults_read_started = true
        desktop_entries_read()
        read_start(&defaults_read)
    }
    read_end(figer, &defaults_read)
    if len(defaults_read.changes) > 0 {
        return
    }
    for &waiting, category in defaults_waiting {
        if id, picked := waiting.?; picked {
            command := make([dynamic]string, context.temp_allocator)
            append(&command, "xdg-mime", "default", strings.concatenate({id, ".desktop"}, context.temp_allocator))
            append(&command, ..DEFAULTS_TYPES[category])
            read_change_start(&defaults_read, ..command[:])
            delete(id)
            waiting = nil
            return
        }
    }
}

defaults_act :: proc(figer: ^Figer, event: Event) {
    change, changed := event.(Change)
    if !changed {
        return
    }
    for name, category in DEFAULTS_NAMES {
        if name != change.name {
            continue
        }
        id, set := defaults_choices[category][DEFAULTS_CYCLES[category].chosen].?
        if !set {
            say(figer, "xdg-mime cannot unset a default; pick an app")
            defaults_show()
            return
        }
        defaults_pick(&defaults_waiting[category], id)
        defaults_pick(&defaults_picked[category], id)
    }
}

// Each category's first type: the one its row shows.
defaults_read_begin :: proc() {
    defaults_report = {}
    for types, category in DEFAULTS_TYPES {
        read_job_start(&defaults_read, category, "xdg-mime", "query", "default", types[0])
    }
}

// "firefox.desktop", or nothing when none is set.
defaults_take :: proc(figer: ^Figer, category: Defaults_Category, output: string, ran: bool) {
    id := strings.trim_suffix(strings.trim_space(output), ".desktop")
    if ran && id != "" {
        defaults_report[category] = strings.clone(id, read_allocator(&defaults_read))
    }
}

defaults_pick :: proc(pick: ^Maybe(string), id: string) {
    if earlier, picked := pick.?; picked {
        delete(earlier)
    }
    pick^ = strings.clone(id)
}

// Each row's choices: the apps that list any of its types, and the one set when it lists none.
// While a set waits or runs, or a read follows this one, a picked row shows its pick: this read
// may be older than the set.
defaults_show :: proc() {
    allocator := read_allocator(&defaults_read)
    settling := len(defaults_read.changes) > 0 || defaults_read.again
    for waiting in defaults_waiting {
        settling |= waiting != nil
    }
    for types, category in DEFAULTS_TYPES {
        cycle := DEFAULTS_CYCLES[category]
        clear(&cycle.choices)
        clear(&defaults_choices[category])
        cycle.chosen = 0
        current, set := defaults_report[category].?
        if !set {
            append(&cycle.choices, "not set")
            append(&defaults_choices[category], nil)
        }
        listed := false
        for entry in desktop_entries {
            is_current := set && entry.id == current
            if !is_current && !defaults_lists_any(entry, types) {
                continue
            }
            if is_current {
                listed = true
                cycle.chosen = len(cycle.choices)
            }
            append(&cycle.choices, entry.name)
            append(&defaults_choices[category], entry.id)
        }
        if set && !listed {
            cycle.chosen = len(cycle.choices)
            append(&cycle.choices, strings.clone(current, allocator))
            append(&defaults_choices[category], current)
        }
        if picked, ok := defaults_picked[category].?; ok && settling {
            for choice, index in defaults_choices[category] {
                if choice == picked {
                    cycle.chosen = index
                }
            }
        }
    }
    if !settling {
        for &picked in defaults_picked {
            if earlier, ok := picked.?; ok {
                delete(earlier)
            }
            picked = nil
        }
    }
}

defaults_lists_any :: proc(entry: Desktop_Entry, types: []string) -> bool {
    for type in types {
        if slice.contains(entry.mime_types, type) {
            return true
        }
    }
    return false
}
