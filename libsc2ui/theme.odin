package ui

import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import mu "../vendor/microui"
import toml "../vendor/toml"
import "sc2"

// Helix scopes, flattened: each one's foreground and background RGBA, 0 where it names none.
Scopes :: map[string][2]u32

FOREGROUND :: 0
BACKGROUND :: 1

// The app's theme: $XDG_CONFIG_HOME/<app_id>/theme.toml in helix's format, one file with its
// [palette]. The theme tool writes it whole, so inherits is not followed. Without it the colors
// follow the host's palette. A thread waits on inotify and wakes the tick when the file changes.
Theme :: struct {
    path:    string,
    scopes:  Scopes,
    themed:  bool,
    changed: bool,  // set by the watcher, taken by the tick
}

theme_open :: proc(theme: ^Theme, app_id: string) {
    config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
    if config == "" {
        config = strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.config"}, context.temp_allocator)
    }
    theme.path = strings.concatenate({config, "/", app_id, "/theme.toml"})
    theme_load(theme)
    thread.create_and_start_with_poly_data(theme, theme_watch, self_cleanup = true)
}

// Reloads when the watcher saw a change since the last tick.
theme_take :: proc(theme: ^Theme) {
    if sync.atomic_exchange(&theme.changed, false) {
        theme_load(theme)
    }
}

theme_load :: proc(theme: ^Theme) {
    for name in theme.scopes {
        delete(name)
    }
    clear(&theme.scopes)
    root, problem := toml.parse_file(theme.path, context.temp_allocator)
    theme.themed = problem.type == .None
    if !theme.themed {
        return
    }
    palette := make(map[string]string, context.temp_allocator)
    if table, held := toml.get_table(root, "palette"); held {
        for name, value in table {
            palette[name] = value.(string) or_else ""
        }
    }
    scopes_flatten(&theme.scopes, root, palette, "")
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
        scopes[strings.clone(name)] = style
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

theme_watch :: proc(theme: ^Theme) {
    events, failed := linux.inotify_init1({})
    if failed != .NONE {
        return
    }
    directory := strings.clone_to_cstring(filepath.dir(theme.path))
    if _, failed = linux.inotify_add_watch(events, directory, {.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE}); failed != .NONE {
        return
    }
    wake, _ := strconv.parse_int(os.get_env("SC2_INPUT_FD", context.temp_allocator))
    buffer: [4096]u8
    for {
        if count, _ := linux.read(events, buffer[:]); count <= 0 {
            return
        }
        sync.atomic_store(&theme.changed, true)
        one := u64(1)
        linux.write(linux.Fd(wake), ([^]u8)(&one)[:8])
    }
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
