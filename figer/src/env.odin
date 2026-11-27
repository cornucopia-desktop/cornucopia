// :env, the session's environment: PATH dirs, EDITOR and BROWSER, in
// ~/.config/environment.d/figer.conf, which figer writes whole and fig-session reads at login
// (ws.md decision 18). Enter in "Add to PATH" adds the dir first; an open dir moves or goes.
package figer

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"

Env :: struct {
    editor, browser: Cycle,
    directory:       Text,
    path:            Outline,
}

// An open dir's form, buttons only.
Env_Item :: struct {}

Env_Variable :: enum {
    Editor,
    Browser,
}

ENV_KEYS := [Env_Variable]string {
    .Editor  = "EDITOR",
    .Browser = "BROWSER",
}
ENV_NAMES := [Env_Variable]string {
    .Editor  = "editor",
    .Browser = "browser",
}
ENV_CYCLES := [Env_Variable]^Cycle {
    .Editor  = &env.editor,
    .Browser = &env.browser,
}
// The apps a variable offers: those listing any of its types, and for EDITOR only terminal ones,
// since a caller waits on it.
ENV_TYPES := [Env_Variable][]string {
    .Editor  = {"text/plain"},
    .Browser = {"x-scheme-handler/http", "x-scheme-handler/https"},
}
ENV_TERMINAL_ONLY := [Env_Variable]bool {
    .Editor  = true,
    .Browser = false,
}

env: Env
env_item: Env_Item
env_directories: [dynamic]string                 // as written: "$HOME/bin", "/opt/bin"
env_values: [Env_Variable]Maybe(string)          // a program, or nil for no line
env_choices: [Env_Variable][dynamic]Maybe(string)
env_opened: map[string]bool                      // by dir, so it outlives a move
env_texts: virtual.Arena                         // the dirs' labels, until the next show
env_started: bool
env_said: bool

@(init)
env_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"env", paged(env_page, &env, env_fill, env_act)})
}

env_fill :: proc(figer: ^Figer, query: string) {
    if env_started {
        return
    }
    env_started = true
    env.path.form = env_item_page.controls
    desktop_entries_read()
    env_file_read()
    env_show()
}

env_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Change:
        for name, variable in ENV_NAMES {
            if name == event.name {
                cycle := ENV_CYCLES[variable]
                env_value_set(variable, env_choices[variable][cycle.chosen])
                env_file_write(figer)
            }
        }
    case Press:
        if event.name == "directory" {
            env_directory_add(figer, string(env.directory.buffer[:env.directory.length]))
        }
    case Pick:
        directory := env_directories[event.row]
        open := !env_opened[directory]
        if directory not_in env_opened {
            directory = strings.clone(directory)
        }
        env_opened[directory] = open
        env.path.items[event.row].open = open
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
        other := name == "up" ? row - 1 : row + 1
        if other < 0 || other >= len(env_directories) {
            return
        }
        passed := 1 + (env_opened[env_directories[other]] ? len(env.path.form) : 0)
        env.path.cursor += name == "up" ? -passed : passed
        env_directories[row], env_directories[other] = env_directories[other], env_directories[row]
    case "remove":
        delete(env_directories[row])
        ordered_remove(&env_directories, row)
    }
    env_file_write(figer)
}

// value may be the one held, so it is cloned before that goes.
env_value_set :: proc(variable: Env_Variable, value: Maybe(string)) {
    earlier := env_values[variable]
    env_values[variable] = nil
    if program, set := value.?; set {
        env_values[variable] = strings.clone(program)
    }
    if held, set := earlier.?; set {
        delete(held)
    }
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
        for name, variable in ENV_KEYS {
            if key == name {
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
    for name, variable in ENV_KEYS {
        if program, set := env_values[variable].?; set {
            append(&lines, strings.concatenate({name, "=\"", program, "\""}, context.temp_allocator))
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
        written := strings.concatenate({path, ".new"}, context.temp_allocator)
        if os.write_entire_file_from_string(written, text) != nil || os.rename(written, path) != nil {
            say(figer, strings.concatenate({"cannot write ", path}, context.temp_allocator))
        }
    }
    if !env_said {
        env_said = true
        say(figer, "the environment changes at the next login")
    }
    env_show()
}

env_file_path :: proc() -> string {
    config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
    if config == "" {
        config = strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.config"}, context.temp_allocator)
    }
    return strings.concatenate({config, "/environment.d/figer.conf"}, context.temp_allocator)
}

// Text fig-session's eval keeps as it is inside double quotes.
env_writable :: proc(text: string) -> bool {
    return !strings.contains_any(text, "\"\\`$\n")
}

// Each variable's choices: "not set", the programs of the apps it offers, and the one set when
// none of them is it. The dirs, "~/" for $HOME, missing ones marked.
env_show :: proc() {
    for types, variable in ENV_TYPES {
        cycle := ENV_CYCLES[variable]
        clear(&cycle.choices)
        clear(&env_choices[variable])
        append(&cycle.choices, "not set")
        append(&env_choices[variable], nil)
        cycle.chosen = 0
        current, set := env_values[variable].?
        for entry in desktop_entries {
            program := env_program(entry.exec)
            if (ENV_TERMINAL_ONLY[variable] && !entry.terminal) || !defaults_lists_any(entry, types) || !env_writable(program) {
                continue
            }
            env_choice_add(variable, program)
        }
        if set {
            env_choice_add(variable, current)
            for choice, index in env_choices[variable] {
                if choice == current {
                    cycle.chosen = index
                }
            }
        }
    }
    clear(&env.path.items)
    virtual.arena_free_all(&env_texts)
    for directory in env_directories {
        shown, expanded := directory, directory
        if strings.has_prefix(directory, "$HOME") {
            rest := directory[len("$HOME"):]
            shown = strings.concatenate({"~", rest}, context.temp_allocator)
            expanded = strings.concatenate({os.get_env("HOME", context.temp_allocator), rest}, context.temp_allocator)
        }
        if !os.exists(expanded) {
            shown = strings.concatenate({shown, " · missing"}, context.temp_allocator)
        }
        append(&env.path.items, Outline_Item{strings.clone(shown, virtual.arena_allocator(&env_texts)), env_opened[directory], &env_item})
    }
}

// Once each.
env_choice_add :: proc(variable: Env_Variable, program: string) {
    for choice in env_choices[variable] {
        if choice == program {
            return
        }
    }
    append(&ENV_CYCLES[variable].choices, program)
    append(&env_choices[variable], program)
}

// An Exec's program: its first word.
env_program :: proc(exec: string) -> string {
    program, _, _ := strings.partition(exec, " ")
    return program
}
