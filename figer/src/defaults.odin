// :defaults, the apps that open each kind of file, through xdg-mime. A row is a category of MIME
// types set together, and shows the first one's app; stepping it sets every type of the category to
// the next app whose desktop entry lists any of them. One set runs at a time, since two xdg-mime
// runs at once lose each other's lines of mimeapps.list; a row stepped meanwhile sets its last pick.
package figer

import "base:runtime"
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

// Each category's row: its name in defaults.page, its field, and the MIME types it sets together.
Defaults_Row :: struct {
    name:  string,
    cycle: ^Cycle,
    types: []string,
}

DEFAULTS_ROWS := [Defaults_Category]Defaults_Row {
    .Browser = {"browser", &defaults.browser, {"x-scheme-handler/http", "x-scheme-handler/https", "text/html"}},
    .Mail    = {"mail", &defaults.mail, {"x-scheme-handler/mailto"}},
    .Files   = {"files", &defaults.files, {"inode/directory"}},
    .Text    = {"text", &defaults.text, {"text/plain"}},
    .Pdf     = {"pdf", &defaults.pdf, {"application/pdf"}},
    .Images  = {"images", &defaults.images, {"image/png", "image/jpeg", "image/gif", "image/webp"}},
    .Video   = {"video", &defaults.video, {"video/mp4", "video/x-matroska", "video/webm"}},
    .Audio   = {"audio", &defaults.audio, {"audio/mpeg", "audio/flac", "audio/ogg"}},
}

defaults: Defaults
defaults_read := Read(Defaults_Category){begin = defaults_read_begin, take = defaults_take, show = defaults_show}
defaults_report: [Defaults_Category]Maybe(string)  // the desktop id set, of the read running
defaults_asked: bit_set[Defaults_Category]         // what the next read asks xdg-mime; it keeps the rest
defaults_choices: [Defaults_Category][dynamic]Maybe(string)  // the desktop id of each choice; nil for "not set"
defaults_waiting: [Defaults_Category]Text  // a row's pick while another set runs
defaults_picked: [Defaults_Category]Text   // a row's last pick, shown until a read after its set

@(init)
defaults_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"defaults", paged(defaults_page, &defaults, defaults_start, defaults_fill, defaults_act), false})
}

defaults_start :: proc(figer: ^Figer) {
    desktop_entries_read()
    for category in Defaults_Category {
        defaults_asked += {category}
    }
    read_start(&defaults_read)
}

defaults_fill :: proc(figer: ^Figer, query: string) {
    read_end(figer, &defaults_read)
    if len(defaults_read.changes) > 0 {
        return
    }
    for &waiting, category in defaults_waiting {
        if waiting.length > 0 {
            command := make([dynamic]string, context.temp_allocator)
            append(&command, "xdg-mime", "default", strings.concatenate({text_string(&waiting), ".desktop"}, context.temp_allocator))
            append(&command, ..DEFAULTS_ROWS[category].types)
            read_change_start(&defaults_read, ..command[:])
            defaults_asked += {category}
            waiting.length = 0
            return
        }
    }
}

defaults_act :: proc(figer: ^Figer, event: Event) {
    change, changed := event.(Change)
    if !changed {
        return
    }
    for row, category in DEFAULTS_ROWS {
        if row.name != change.name {
            continue
        }
        id, set := defaults_choices[category][row.cycle.chosen].?
        if !set {
            say(figer, "xdg-mime cannot unset a default; pick an app")
            defaults_show()
            return
        }
        defaults_waiting[category].length = copy(defaults_waiting[category].buffer[:], id)
        defaults_picked[category] = defaults_waiting[category]
    }
}

// Each asked category's first type: the one its row shows. The rest move from the arena shown, which
// the next read frees.
defaults_read_begin :: proc() {
    for row, category in DEFAULTS_ROWS {
        if category in defaults_asked {
            defaults_report[category] = nil
            read_job_start(&defaults_read, category, "xdg-mime", "query", "default", row.types[0])
        } else if id, set := defaults_report[category].?; set {
            defaults_report[category] = strings.clone(id, read_allocator(&defaults_read))
        }
    }
    // a set still running can end after this read asked
    if len(defaults_read.changes) == 0 {
        defaults_asked = {}
    }
}

// "firefox.desktop", or nothing when none is set.
defaults_take :: proc(figer: ^Figer, category: Defaults_Category, output: string, ran: bool) {
    id := strings.trim_suffix(strings.trim_space(output), ".desktop")
    if ran && id != "" {
        defaults_report[category] = strings.clone(id, read_allocator(&defaults_read))
    }
}

// Each row's choices: the apps that list any of its types, and the one set when it lists none.
// While a set waits or runs, or a read follows this one, a picked row shows its pick: this read
// may be older than the set.
defaults_show :: proc() {
    settling := len(defaults_read.changes) > 0 || defaults_read.again
    for waiting in defaults_waiting {
        settling |= waiting.length > 0
    }
    for row, category in DEFAULTS_ROWS {
        cycle := row.cycle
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
            if !is_current && !desktop_entry_lists_any(entry, row.types) {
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
            append(&cycle.choices, current)
            append(&defaults_choices[category], current)
        }
        if picked := text_string(&defaults_picked[category]); picked != "" && settling {
            for choice, index in defaults_choices[category] {
                if choice == picked {
                    cycle.chosen = index
                }
            }
        }
    }
    if !settling {
        defaults_picked = {}
    }
}
