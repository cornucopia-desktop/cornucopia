// :apps, the default home: the apps, and the home names while the query starts with ':'.
package figer

import "base:runtime"
import "core:strings"
import ui "libs:libsc2ui/src"
import "exec_line"

Apps :: struct {
    apps: Rows,
}

// What a row of the list starts.
Apps_Target :: union {
    Desktop_Entry,
    Home,
}

apps: Apps
apps_targets: [dynamic]Apps_Target
apps_query: Text

@(init)
apps_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"apps", paged(apps_page, &apps, apps_start, apps_fill, apps_act), true})
}

apps_start :: proc(figer: ^Figer) {
    desktop_entries_read()
    apps_filter("")
}

apps_fill :: proc(figer: ^Figer, query: string) {
    if query != text_string(&apps_query) {
        apps_filter(query)
    }
}

// The rows for the query: home names after a ':', else the apps whose name has it, those it
// starts first.
apps_filter :: proc(query: string) {
    apps_query.length = copy(apps_query.buffer[:], query)
    clear(&apps.apps.items)
    clear(&apps_targets)
    apps.apps.list.cursor = 0
    if strings.has_prefix(query, ":") {
        for home in homes {
            if strings.has_prefix(home.name, query[1:]) {
                append(&apps.apps.items, ui.Item{icon = ui.Icon_Name("system-run"), label = home.name})
                append(&apps_targets, home)
            }
        }
        return
    }
    // (hole figer-apps-fuzzy-frecency :tags (figer post-release-feature) :sev gap) :apps matches by plain substring on entry.name only; it ignores GenericName, Keywords and Exec, does no fuzzy matching (frizbee is already vendored), and has no frecency ranking.
    wanted := strings.to_lower(query, context.temp_allocator)
    for starts in ([?]bool{true, false}) {
        for entry in desktop_entries {
            name := strings.to_lower(entry.name, context.temp_allocator)
            if !entry.no_display && strings.has_prefix(name, wanted) == starts && strings.contains(name, wanted) {
                append(&apps.apps.items, ui.Item{icon = ui.Icon_App(entry.id), label = entry.name})
                append(&apps_targets, entry)
            }
        }
    }
}

apps_act :: proc(figer: ^Figer, event: Event) {
    pick, picked := event.(Pick)
    if !picked {
        return
    }
    switch target in apps_targets[pick.row] {
    case Desktop_Entry:
        if target.terminal {
            run(figer, target.exec)
            return
        }
        // An sc2 app's Exec starts with sc2: it takes figer's window. Any other starts on its own.
        if words, ok := exec_line.words(target.exec, context.temp_allocator); ok && len(words) > 1 && words[0] == "sc2" && ui.hand_off(figer, words[1:]) {
            return
        }
        ui.shell_detach(target.exec)
        ui.quit(figer)
    case Home:
        open(figer, target.name)
    }
}
