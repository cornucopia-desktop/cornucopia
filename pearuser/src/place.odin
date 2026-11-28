// pearuser's state, as a line reads it from a source and writes it to a sink. Values are text.
package pearuser

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import mu "../../vendor/microui"
import "archive"
import "listing"
import "terminal"
import "text"

Source :: struct {
    name: string,
    read: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool),
}

Sink :: struct {
    name:  string,
    write: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool),
}

// (hole place-removal :tags lines :needs (conf-lines op-completion) :sev polish) the places, line.odin's parser and Waiting stay until lines are pearline over bash.
// pick, pick-folder and grep are the picker's: Pick sources, which line_run opens.
SOURCES := [?]Source {
    {">", own_read},
    {"tab", tab_read},
    {"lock", lock_read},
    {"sidebar", sidebar_read},
    {"workspace", workspace_read},
    {"folder", folder_read},
    {"cursor", cursor_read},
    {"cl", command_line_read},
    {"history", history_read},
    {"grammars", grammars_read},
    {"drive", drive_read},
}

SINKS := [?]Sink {
    {"<", own_write},
    {"tab", tab_write},
    {"tabs", tabs_write},
    {"lock", lock_write},
    {"sidebar", sidebar_write},
    {"workspace", workspace_write},
    {"folder", folder_write},
    {"cl", command_line_write},
    {"history", history_write},
    {"status", status_write},
    {"bookmarks", bookmarks_write},
    {"close", close_write},
    {"terminal", terminal_write},
    {"files", files_write},
    {"eject", eject_write},
}

place_read :: proc(pearuser: ^Pearuser, name: string) -> (value, problem: string, ok: bool) {
    if source, found := source_find(name); found {
        return source.read(pearuser)
    }
    return "", fmt.tprintf("no source %s", name), false
}

source_find :: proc(name: string) -> (source: Source, found: bool) {
    for each in SOURCES {
        if each.name == name {
            return each, true
        }
    }
    return
}

place_write :: proc(pearuser: ^Pearuser, name, value: string) -> (problem: string, ok: bool) {
    for sink in SINKS {
        if sink.name == name {
            return sink.write(pearuser, value)
        }
    }
    return fmt.tprintf("no sink %s", name), false
}

// The shown tab's own value: a text tab's selection, a listing's selected paths, one a line, or
// the cursor's entry when none is selected.
@(private = "file")
own_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return "", "t0 has no value", false
    }
    #partial switch &body in pearuser.tabs[index].body {
    case text.Text:
        if selected, has_selection := text.selection(&body); has_selection {
            return selected, "", true
        }
    case listing.Listing:
        if selected := listing.selected_paths(&body); selected != "" {
            return selected, "", true
        }
        if path, on_entry := listing.cursor_path(&body); on_entry {
            return path, "", true
        }
    case:
        return "", "this view has no value", false
    }
    return "", "nothing is selected", false
}

// A text tab puts it in place of the selection, or at the caret. A listing selects the paths,
// one a line, which must all be in its folder.
@(private = "file")
own_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return "t0 has no value", false
    }
    #partial switch &body in pearuser.tabs[index].body {
    case text.Text:
        text.selection_replace(&body, value)
        return "", true
    case listing.Listing:
        if missing, selected := listing.select_paths(&body, value); !selected {
            return fmt.tprintf("not in this folder: %s", missing), false
        }
        return "", true
    }
    return "this view takes no value", false
}

// The drive under the places cursor: its device's path.
@(private = "file")
drive_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    rows := places_rows(pearuser)
    if pearuser.places.cursor < len(rows) {
        if row, is_drive := rows[pearuser.places.cursor].(Place_Drive); is_drive {
            return pearuser.drives.devices[row].path, "", true
        }
    }
    return "", "the places cursor is not on a drive", false
}

// A device's path written unmounts, locks or powers it off, as figer's eject does.
@(private = "file")
eject_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    return drive_eject(pearuser, strings.trim_space(value))
}

// A tab's number written closes it.
@(private = "file")
close_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    number, number_problem, is_number := number_read("close", value)
    if !is_number {
        return number_problem, false
    }
    switch {
    case number == 0:
        return "t0 does not close", false
    case number < 1 || number > len(pearuser.tabs):
        return fmt.tprintf("no tab %d", number), false
    }
    tab_close(pearuser, Tab_Index(number - 1))
    return "", true
}

// A folder written turns the shown tab into a shell there.
@(private = "file")
terminal_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return "t0 is a terminal already", false
    }
    folder, folder_problem, is_folder := folder_value_read(value)
    if !is_folder {
        return folder_problem, false
    }
    tab_terminal(&pearuser.tabs[index], folder)
    return "", true
}

// A folder written turns the shown tab into a listing there; a terminal running a job refuses.
@(private = "file")
files_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return "t0 stays a terminal", false
    }
    if shell, is_terminal := &pearuser.tabs[index].body.(terminal.Terminal); is_terminal && terminal.busy(shell) {
        return terminal.REFUSAL_TEXTS[.Busy], false
    }
    folder, folder_problem, is_folder := folder_value_read(value)
    if !is_folder {
        return folder_problem, false
    }
    tab_listing(&pearuser.tabs[index], folder)
    return "", true
}

// Folders, one a line, each added to the config as a (bookmark :path ...) form.
@(private = "file")
bookmarks_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    forms_text := strings.builder_make(context.temp_allocator)
    for line in strings.split_lines(strings.trim_space(value), context.temp_allocator) {
        folder, folder_problem, is_folder := folder_value_read(line)
        if !is_folder {
            return folder_problem, false
        }
        quoted, _ := strings.replace_all(home_shorten(folder), "\\", "\\\\", context.temp_allocator)
        quoted, _ = strings.replace_all(quoted, "\"", "\\\"", context.temp_allocator)
        fmt.sbprintf(&forms_text, "(bookmark :path \"%s\")\n", quoted)
    }
    config := fmt.tprintf("%s/%s", ui.config_home(), pearuser.config_path)
    file, open_problem := os.open(config, {.Write, .Append, .Create})
    if open_problem != nil {
        return fmt.tprintf("cannot open %s: %s", config, os.error_string(open_problem)), false
    }
    defer os.close(file)
    if _, write_problem := os.write_string(file, strings.to_string(forms_text)); write_problem != nil {
        return fmt.tprintf("cannot write %s: %s", config, os.error_string(write_problem)), false
    }
    return "", true
}

// The shown tab's number, counted from 1; t0 is 0.
@(private = "file")
tab_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    switch index in pearuser.shown {
    case T0:
        return "0", "", true
    case Tab_Index:
        return fmt.tprint(int(index) + 1), "", true
    }
    return
}

@(private = "file")
tab_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    number, problem_found, found := number_read("tab", value)
    if !found {
        return problem_found, false
    }
    switch {
    case number == 0:
        pearuser.shown = T0{}
    case number >= 1 && number <= len(pearuser.tabs):
        pearuser.shown = Tab_Index(number - 1)
    case:
        return fmt.tprintf("no tab %d", number), false
    }
    return "", true
}

// A path written opens a tab, relative ones under the workspace. path:LINE, as grep gives, opens
// path with the caret on that line, counted from 1.
@(private = "file")
tabs_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    path, path_problem, resolved := line_path_resolve(pearuser, strings.trim_space(value))
    if !resolved {
        return path_problem, false
    }
    if file, _, inside := archive.path_split(path); inside {
        return archive_path_open(pearuser, file, path)
    }
    if os.exists(path) {
        tab_open(pearuser, path)
        return "", true
    }
    colon := strings.last_index_byte(path, ':')
    number, is_number := strconv.parse_int(path[colon + 1:], 10)
    if colon < 0 || !is_number || number < 1 || !os.exists(path[:colon]) {
        return fmt.tprintf("no such file %s", path), false
    }
    count := len(pearuser.tabs)
    tab_open(pearuser, path[:colon])
    if len(pearuser.tabs) > count {
        if shown, is_text := &pearuser.tabs[count].body.(text.Text); is_text {
            text.go_to_line(shown, number - 1)
        }
    }
    return "", true
}

@(private = "file")
lock_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    tab, problem_found, found := shown_tab(pearuser)
    if !found {
        return "", problem_found, false
    }
    return tab.locked ? "true" : "false", "", true
}

@(private = "file")
lock_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    tab, problem_found, found := shown_tab(pearuser)
    if !found {
        return problem_found, false
    }
    locked, truth_problem, is_truth := truth_read("lock", value)
    if !is_truth {
        return truth_problem, false
    }
    tab.locked = locked
    return "", true
}

// Whether the sidebar is the pane that has the keys.
@(private = "file")
sidebar_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    return pearuser.pane == .Sidebar ? "true" : "false", "", true
}

@(private = "file")
sidebar_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    sidebar, truth_problem, is_truth := truth_read("sidebar", value)
    if !is_truth {
        return truth_problem, false
    }
    if !sidebar {
        mu.set_focus(pearuser.ctx, 0)
    }
    pearuser.pane = sidebar ? .Sidebar : .Area
    return "", true
}

@(private = "file")
workspace_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    return pearuser.workspace, "", true
}

// A folder written is cd'd to in t0, which makes it the workspace.
@(private = "file")
workspace_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    folder, folder_problem, is_folder := folder_value_read(value)
    if !is_folder {
        return folder_problem, false
    }
    if refusal, refused := terminal.go(&pearuser.t0, folder).?; refused {
        return fmt.tprintf("t0 cannot cd: %s", terminal.REFUSAL_TEXTS[refusal]), false
    }
    return "", true
}

// The shown tab's; t0's is the workspace.
folder_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return pearuser.workspace, "", true
    }
    if folder, has_folder := tab_folder(&pearuser.tabs[index]); has_folder {
        return folder, "", true
    }
    return "", "this tab has no folder", false
}

// A listing goes there.
@(private = "file")
folder_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    shown, listing_problem, is_listing := shown_listing(pearuser)
    if !is_listing {
        return listing_problem, false
    }
    if file, _, inside := archive.path_split(path_read(value)); inside {
        return archive_folder_go(pearuser, shown, file, path_read(value))
    }
    folder, folder_problem, is_folder := folder_value_read(value)
    if !is_folder {
        return folder_problem, false
    }
    listing.go(shown, folder)
    return "", true
}

// The entry under a listing's cursor.
@(private = "file")
cursor_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    shown, problem_found, found := shown_listing(pearuser)
    if !found {
        return "", problem_found, false
    }
    if path, on_entry := listing.cursor_path(shown); on_entry {
        return path, "", true
    }
    return "", "the folder is empty", false
}

@(private = "file")
command_line_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    field := &pearuser.command_line
    return strings.clone(string(field.text[:field.length]), context.temp_allocator), "", true
}

// Text written is staged: the command line opens with it, and enter runs it.
@(private = "file")
command_line_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    field_open(pearuser, &pearuser.command_line, value)
    return "", true
}

// A listing's spot in its history: how many folders lie back.
@(private = "file")
history_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    shown, problem_found, found := shown_listing(pearuser)
    if !found {
        return "", problem_found, false
    }
    return fmt.tprint(len(shown.back)), "", true
}

// Moves there without adding to it.
@(private = "file")
history_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    shown, listing_problem, is_listing := shown_listing(pearuser)
    if !is_listing {
        return listing_problem, false
    }
    spot, number_problem, is_number := number_read("history", value)
    if !is_number {
        return number_problem, false
    }
    if spot < 0 || spot > len(shown.back) + len(shown.forward) {
        return fmt.tprintf("no spot %d in the history", spot), false
    }
    for len(shown.back) > spot {
        listing.back(shown)
    }
    for len(shown.back) < spot {
        listing.forward(shown)
    }
    return "", true
}

// The grammar tab's number, opening it if none is.
@(private = "file")
grammars_read :: proc(pearuser: ^Pearuser) -> (value, problem: string, ok: bool) {
    return fmt.tprint(grammar_tab_index(pearuser) + 1), "", true
}

@(private = "file")
status_write :: proc(pearuser: ^Pearuser, value: string) -> (problem: string, ok: bool) {
    say(pearuser, strings.trim_space(value))
    return "", true
}

@(private = "file")
shown_tab :: proc(pearuser: ^Pearuser) -> (tab: ^Tab, problem: string, ok: bool) {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return nil, "t0 has no lock", false
    }
    return &pearuser.tabs[index], "", true
}

@(private = "file")
number_read :: proc(place, value: string) -> (number: int, problem: string, ok: bool) {
    number, ok = strconv.parse_int(strings.trim_space(value))
    if !ok {
        return 0, fmt.tprintf("%s takes a number, not %q", place, value), false
    }
    return number, "", true
}


@(private = "file")
truth_read :: proc(place, value: string) -> (truth: bool, problem: string, ok: bool) {
    switch strings.trim_space(value) {
    case "true":
        return true, "", true
    case "false":
        return false, "", true
    }
    return false, fmt.tprintf("%s takes true or false, not %q", place, value), false
}

// A folder written to a sink. Temp-allocated.
@(private = "file")
folder_value_read :: proc(value: string) -> (folder, problem: string, ok: bool) {
    folder = path_read(value)
    if !os.is_dir(folder) {
        return "", fmt.tprintf("not a folder: %s", folder), false
    }
    return folder, "", true
}
