package ui

import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import mu "../vendor/microui"
import toml "../vendor/toml"
import "sc2"

// Helix scopes, flattened: each one's foreground and background RGBA, 0 where it names none.
Scopes :: map[string][2]u32

FOREGROUND :: 0
BACKGROUND :: 1

// The app's theme: $XDG_CONFIG_HOME/<app_id>/theme.toml in helix's format, inherits followed as
// helix does. Without it the colors follow the host's palette. A reader waits on inotify and
// wakes the tick when the file changes.
Theme :: struct {
    path:    string,
    scopes:  Scopes,
    themed:  bool,
    changed: bool,  // set by the watcher, taken by the tick
    events:  linux.Fd,  // inotify on the theme's folder
}

theme_open :: proc(theme: ^Theme, app_id: string) {
    theme.path = strings.concatenate({config_home(), "/", app_id, "/theme.toml"})
    theme_load(theme)
    events, failed := linux.inotify_init1({})
    if failed != .NONE {
        return
    }
    directory := strings.clone_to_cstring(filepath.dir(theme.path), context.temp_allocator)
    if _, failed = linux.inotify_add_watch(events, directory, {.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE}); failed != .NONE {
        linux.close(events)
        return
    }
    theme.events = events
    reader_start(theme, theme_wait)
}

config_home :: proc() -> string {
    config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
    if config != "" {
        return config
    }
    return strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.config"}, context.temp_allocator)
}

// The app's config file: $XDG_CONFIG_HOME/<app_id>/<name> first, then each of $XDG_DATA_DIRS,
// where a distro ships the default. "" when there is none.
config_find :: proc(app_id, name: string) -> string {
    data := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
    for directory in strings.split(strings.concatenate({config_home(), ":", data != "" ? data : "/usr/local/share:/usr/share"}, context.temp_allocator), ":", context.temp_allocator) {
        path := strings.concatenate({directory, "/", app_id, "/", name}, context.temp_allocator)
        if directory != "" && os.exists(path) {
            return path
        }
    }
    return ""
}

// Reloads when the watcher saw a change since the last tick.
theme_take :: proc(theme: ^Theme) {
    if sync.atomic_exchange(&theme.changed, false) {
        theme_load(theme)
    }
}

INHERIT_MAX :: 4  // deeper than helix ships, and a cycle cannot spin

// A child's palette entries win over its parents', and every file's scopes are read with the
// merged palette, so a theme that only changes the palette changes its parents' scopes too.
// (hole theme-forms :tags ui :sev gap) themes are helix TOML; decision 12 makes them forms, written by the theme tool.
theme_load :: proc(theme: ^Theme) {
    for name in theme.scopes {
        delete(name)
    }
    clear(&theme.scopes)
    chain := make([dynamic]^toml.Table, context.temp_allocator)  // the file first, then its parents
    path := theme.path
    for _ in 0 ..< INHERIT_MAX {
        root, problem := toml.parse_file(path, context.temp_allocator)
        if problem.type != .None {
            break
        }
        append(&chain, root)
        parent := toml.get_string(root, "inherits") or_break
        path = theme_find(parent, filepath.dir(theme.path)) or_break
    }
    theme.themed = len(chain) > 0
    palette := make(map[string]string, context.temp_allocator)
    #reverse for root in chain {
        if table, held := toml.get_table(root, "palette"); held {
            for name, value in table {
                palette[name] = value.(string) or_else ""
            }
        }
    }
    #reverse for root in chain {
        scopes_flatten(&theme.scopes, root, palette, "")
    }
}

// Where helix looks for a parent theme: beside the file, the user's helix themes, helix's own.
theme_find :: proc(name, directory: string) -> (path: string, found: bool) {
    runtime := os.get_env("HELIX_RUNTIME", context.temp_allocator)
    directories := [?]string{
        directory, strings.concatenate({config_home(), "/helix/themes"}, context.temp_allocator),
        strings.concatenate({runtime, "/themes"}, context.temp_allocator),
        "/usr/share/helix/runtime/themes", "/usr/lib/helix/runtime/themes",
    }
    for candidate in directories {
        path = strings.concatenate({candidate, "/", name, ".toml"}, context.temp_allocator)
        if os.exists(path) {
            return path, true
        }
    }
    return "", false
}

// A table is a style when it has fg or bg, and a namespace of dotted keys otherwise.
scopes_flatten :: proc(scopes: ^Scopes, table: ^toml.Table, palette: map[string]string, prefix: string) {
    for key, value in table {
        if prefix == "" && (key == "palette" || key == "inherits") {
            continue
        }
        name := prefix == "" ? key : strings.concatenate({prefix, ".", key}, context.temp_allocator)
        style: [2]u32
        #partial switch variant in value {
        case string:
            style[FOREGROUND] = color_named(palette, variant)
        case ^toml.Table:
            foreground, has_foreground := toml.get_string(variant, "fg")
            background, has_background := toml.get_string(variant, "bg")
            if !has_foreground && !has_background {
                scopes_flatten(scopes, variant, palette, name)
                continue
            }
            style = {color_named(palette, foreground), color_named(palette, background)}
        }
        if name in scopes {
            scopes[name] = style  // a child's scope over its parent's; the key is already owned
        } else {
            scopes[strings.clone(name)] = style
        }
    }
}

// "#rrggbb" or a palette name for one; helix's terminal color names are not followed.
color_named :: proc(palette: map[string]string, name: string) -> u32 {
    text := palette[name] or_else name
    if len(text) != 7 || text[0] != '#' {
        return 0
    }
    value, ok := strconv.parse_uint(text[1:], 16)
    return ok ? u32(value) << 8 | 0xff : 0
}

// On the reader thread: each change to the theme's folder.
theme_wait :: proc(theme: ^Theme) -> bool {
    buffer: [4096]u8
    if count, _ := linux.read(theme.events, buffer[:]); count <= 0 {
        return false
    }
    sync.atomic_store(&theme.changed, true)
    return true
}

// The host's base16 palette said as the same scopes, so one mapping serves both.
palette_scopes :: proc(screen: ^sc2.Screen) -> Scopes {
    palette := screen.host_palette
    scopes := make(Scopes, context.temp_allocator)
    scopes["ui.background"] = {0, palette[0]}
    scopes["ui.text"] = {palette[5], 0}
    scopes["ui.selection"] = {0, palette[2]}
    scopes["ui.statusline"] = {palette[6], palette[1]}
    scopes["ui.menu"] = {0, palette[2]}
    scopes["ui.menu.selected"] = {0, palette[3]}
    scopes["ui.menu.scroll"] = {palette[3], palette[1]}
    scopes["ui.popup"] = {0, palette[1]}
    scopes["ui.cursorline"] = {0, palette[2]}
    return scopes
}

// Buttons are menu entries, inputs are popups, hovered inputs the cursor line. What a theme
// leaves out is mixed from its background and text.
colors_from_scopes :: proc(ctx: ^mu.Context, scopes: Scopes) {
    look :: proc(scopes: Scopes, name: string, channel: int, otherwise: u32) -> mu.Color {
        word := (scopes[name] or_else {})[channel]
        word = word != 0 ? word : otherwise
        return {u8(word >> 24), u8(word >> 16), u8(word >> 8), u8(word)}
    }
    background := color_word(look(scopes, "ui.background", BACKGROUND, 0x000000ff))
    text := color_word(look(scopes, "ui.text", FOREGROUND, 0xffffffff))
    step := proc(background, text: u32, steps: int) -> u32 {
        return mix(background, text, steps, 12)
    }
    ctx.style.colors = {
        .TEXT         = look(scopes, "ui.text", FOREGROUND, text),
        .SELECTION_BG = look(scopes, "ui.selection", BACKGROUND, step(background, text, 3)),
        .BORDER       = {},  // borders are drawn in pixels
        .WINDOW_BG    = look(scopes, "ui.background", BACKGROUND, background),
        .TITLE_BG     = look(scopes, "ui.statusline", BACKGROUND, step(background, text, 1)),
        .TITLE_TEXT   = look(scopes, "ui.statusline", FOREGROUND, text),
        .PANEL_BG     = {},
        .BUTTON       = look(scopes, "ui.menu", BACKGROUND, step(background, text, 2)),
        .BUTTON_HOVER = look(scopes, "ui.menu.selected", BACKGROUND, step(background, text, 4)),
        .BUTTON_FOCUS = look(scopes, "ui.menu.selected", BACKGROUND, step(background, text, 4)),
        .BASE         = look(scopes, "ui.popup", BACKGROUND, step(background, text, 1)),
        .BASE_HOVER   = look(scopes, "ui.cursorline", BACKGROUND, step(background, text, 2)),
        .BASE_FOCUS   = look(scopes, "ui.cursorline", BACKGROUND, step(background, text, 2)),
        .SCROLL_BASE  = look(scopes, "ui.menu.scroll", BACKGROUND, step(background, text, 1)),
        .SCROLL_THUMB = look(scopes, "ui.menu.scroll", FOREGROUND, step(background, text, 4)),
    }
}
