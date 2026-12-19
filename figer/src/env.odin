// :env, the session's environment: PATH dirs, EDITOR and BROWSER, in
// ~/.config/environment.d/figer.conf, which figer writes whole and cornucopia-session reads at login
// (ws.md decision 18). Enter in "Add to PATH" adds the dir first; an open dir moves or goes.
package figer

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"

Env :: struct {
    editor, browser: Cycle,
    directory:       Text,
    path:            Outline,
}

// An open dir's form, buttons only.
Env_Item :: struct {}

// What a job of a read is for.
Env_Part :: enum {
    Missing,
}

Env_Variable :: enum {
    Editor,
    Browser,
}

// Each variable's row: its key, its name in env.page, its field, and the apps it offers: those
// listing any of its types, and for EDITOR only terminal ones, since a caller waits on it.
Env_Row :: struct {
    key, name:     string,
    cycle:         ^Cycle,
    types:         []string,
    terminal_only: bool,
}

ENV_ROWS := [Env_Variable]Env_Row {
    .Editor  = {"EDITOR", "editor", &env.editor, {"text/plain"}, true},
    .Browser = {"BROWSER", "browser", &env.browser, {"x-scheme-handler/http", "x-scheme-handler/https"}, false},
}

env: Env
env_read := Read(Env_Part){begin = env_read_begin, take = env_take, show = env_show_read}
env_report: map[string]struct{}                  // the dirs that are missing, expanded
env_missing: map[string]struct{}                 // of the read shown
env_item: Env_Item
env_directories: [dynamic]string                 // as written: "$HOME/bin", "/opt/bin"
env_values: [Env_Variable]Text                   // a program, or empty for no line
env_choices: [Env_Variable][dynamic]Maybe(string)
env_texts: virtual.Arena                         // the dirs' labels, until the next show
env_said: bool

@(init)
env_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"env", paged(env_page, &env, env_start, env_fill, env_act), false})
}

env_start :: proc(figer: ^Figer) {
    env.path.form = env_item_page.controls
    desktop_entries_read()
    env_file_read()
    env_show()
    read_start(&env_read)
}

env_fill :: proc(figer: ^Figer, query: string) {
    read_end(figer, &env_read)
}

env_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Change:
        for row, variable in ENV_ROWS {
            if row.name != event.name {
                continue
            }
            program, _ := env_choices[variable][row.cycle.chosen].?
            env_value_set(variable, program)
            env_file_write(figer)
        }
    case Press:
        if event.name == "directory" {
            env_directory_add(figer, text_string(&env.directory))
        }
    case Pick:
        outline_flip(&env.path, event.row)
    case Item_Press:
        env_directory_press(figer, event.row, event.name)
    }
}

env_directory_add :: proc(figer: ^Figer, entered: string) {
    typed := strings.trim_space(entered)
    if !env_writable(typed) || strings.contains(typed, ":") {
        say(figer, "a PATH dir holds no : \" \\ ` or $")
        return
    }
    written: string
    switch {
    case typed == "~" || strings.has_prefix(typed, "~/"):
        written = strings.concatenate({"$HOME", typed[1:]})
    case strings.has_prefix(typed, "/"):
        written = strings.clone(typed)
    case:
        say(figer, "a PATH dir starts with / or ~/")
        return
    }
    for directory in env_directories {
        if directory == written {
            say(figer, "already in PATH")
            delete(written)
            return
        }
    }
    inject_at(&env_directories, 0, written)
    env.directory = {}
    env_file_write(figer)
}

// Up and down swap with the next dir; the cursor follows the form it was on.
env_directory_press :: proc(figer: ^Figer, row: int, name: string) {
    switch name {
    case "up", "down":
        direction := name == "up" ? -1 : 1
        other := row + direction
        if other < 0 || other >= len(env_directories) {
            return
        }
        passed := 1 + (env.path.opened[env_directories[other]] ? len(env.path.form) : 0)
        env.path.cursor += direction * passed
        env_directories[row], env_directories[other] = env_directories[other], env_directories[row]
    case "remove":
        delete(env_directories[row])
        ordered_remove(&env_directories, row)
    }
    env_file_write(figer)
}

// program may be the one held; copy moves it in place.
env_value_set :: proc(variable: Env_Variable, program: string) {
    value := &env_values[variable]
    value.length = copy(value.buffer[:], program)
}

// figer's own lines; a line it does not write is dropped at the next write.
env_file_read :: proc() {
    data, error := os.read_entire_file(env_file_path(), context.temp_allocator)
    if error != nil {
        return
    }
    text := string(data)
    for line in strings.split_lines_iterator(&text) {
        key, _, value := strings.partition(strings.trim_space(line), "=")
        value = strings.trim_suffix(strings.trim_prefix(value, "\""), "\"")
        if key == "PATH" {
            for directory in strings.split(strings.trim_suffix(value, ":$PATH"), ":", context.temp_allocator) {
                append(&env_directories, strings.clone(directory))
            }
        }
        for row, variable in ENV_ROWS {
            if key == row.key {
                env_value_set(variable, value)
            }
        }
    }
}

// Every line from the record; with none, the file goes.
env_file_write :: proc(figer: ^Figer) {
    lines := make([dynamic]string, context.temp_allocator)
    if len(env_directories) > 0 {
        joined := strings.join(env_directories[:], ":", context.temp_allocator)
        append(&lines, strings.concatenate({"PATH=\"", joined, ":$PATH\""}, context.temp_allocator))
    }
    for row, variable in ENV_ROWS {
        if program := text_string(&env_values[variable]); program != "" {
            append(&lines, strings.concatenate({row.key, "=\"", program, "\""}, context.temp_allocator))
        }
    }
    path := env_file_path()
    if len(lines) == 0 {
        if os.exists(path) && os.remove(path) != nil {
            say(figer, strings.concatenate({"cannot delete ", path}, context.temp_allocator))
        }
    } else {
        os.make_directory_all(filepath.dir(path))
        text := strings.concatenate({"# Written whole by figer's :env.\n", strings.join(lines[:], "\n", context.temp_allocator), "\n"}, context.temp_allocator)
        if ui.file_replace_with_string(path, text) != nil {
            say(figer, strings.concatenate({"cannot write ", path}, context.temp_allocator))
        }
    }
    if !env_said {
        env_said = true
        say(figer, "the environment changes at the next login")
    }
    env_show()
    read_start(&env_read)
}

env_file_path :: proc() -> string {
    return ui.path_expand("~/.config/environment.d/figer.conf")
}

// Text cornucopia-session's eval keeps as it is inside double quotes.
env_writable :: proc(text: string) -> bool {
    return !strings.contains_any(text, "\"\\`$\n")
}

// Each variable's choices: "not set", the programs of the apps it offers, and the one set when
// none of them is it. Then the dirs.
env_show :: proc() {
    for row, variable in ENV_ROWS {
        cycle := row.cycle
        clear(&cycle.choices)
        clear(&env_choices[variable])
        append(&cycle.choices, "not set")
        append(&env_choices[variable], nil)
        cycle.chosen = 0
        current := text_string(&env_values[variable])
        for entry in desktop_entries {
            program := env_program(entry.exec)
            if (row.terminal_only && !entry.terminal) || !desktop_entry_lists_any(entry, row.types) || !env_writable(program) {
                continue
            }
            env_choice_add(variable, program)
        }
        if current != "" {
            env_choice_add(variable, current)
            for choice, index in env_choices[variable] {
                if choice == current {
                    cycle.chosen = index
                }
            }
        }
    }
    env_path_show()
}

// The dirs, "~/" for $HOME, the ones the last read found missing marked.
env_path_show :: proc() {
    clear(&env.path.items)
    env.path.stale = true
    virtual.arena_free_all(&env_texts)
    for directory in env_directories {
        shown := directory
        if strings.has_prefix(directory, "$HOME") {
            shown = strings.concatenate({"~", directory[len("$HOME"):]}, context.temp_allocator)
        }
        if env_expand(directory) in env_missing {
            shown = strings.concatenate({shown, " · missing"}, context.temp_allocator)
        }
        append(&env.path.items, Outline_Item{key = directory, label = strings.clone(shown, virtual.arena_allocator(&env_texts)), record = &env_item})
    }
}

env_expand :: proc(directory: string) -> string {
    if !strings.has_prefix(directory, "$HOME") {
        return directory
    }
    return strings.concatenate({os.get_env("HOME", context.temp_allocator), directory[len("$HOME"):]}, context.temp_allocator)
}

// A dir on a slow or dead mount can block, so a job looks for them.
env_read_begin :: proc() {
    env_report = make(map[string]struct{}, read_allocator(&env_read))
    expanded := make([dynamic]string, context.temp_allocator)
    for directory in env_directories {
        append(&expanded, env_expand(directory))
    }
    read_work_start(&env_read, .Missing, env_missing_list, ..expanded[:])
}

// A job's work: each of its dirs that is missing, one a line.
env_missing_list :: proc(job: ^Job) {
    missing := strings.builder_make(runtime.heap_allocator())
    for directory in job.command {
        if !os.exists(directory) {
            strings.write_string(&missing, directory)
            strings.write_byte(&missing, '\n')
        }
    }
    job.output = missing.buf[:]
}

env_take :: proc(figer: ^Figer, part: Env_Part, output: string, ran: bool) {
    text := output
    for directory in strings.split_lines_iterator(&text) {
        env_report[strings.clone(directory, read_allocator(&env_read))] = {}
    }
}

env_show_read :: proc() {
    env_missing = env_report
    env_path_show()
}

// Once each.
env_choice_add :: proc(variable: Env_Variable, program: string) {
    for choice in env_choices[variable] {
        if choice == program {
            return
        }
    }
    append(&ENV_ROWS[variable].cycle.choices, program)
    append(&env_choices[variable], program)
}

// An Exec's program: its first word.
env_program :: proc(exec: string) -> string {
    program, _, _ := strings.partition(exec, " ")
    return program
}
