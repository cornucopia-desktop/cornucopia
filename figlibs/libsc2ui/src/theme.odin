package ui

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import base16 "figlibs:libbase16/src"
import forms "figlibs:libforms/src"
import icons "figlibs:libicons/src"
import shapes "figlibs:libshapes/src"
import mu "../../../vendor/microui"

// fig's global.conf: the look when the app's config gives none, as when the user has no
// ~/.config/fig/global.conf for its from to read.
LOOK_BUILT_IN :: #load("../../../global.conf", cstring)

// The app's config, at its config_path. Each value is taken from the first form that has its key:
//     :theme "/usr/share/fig/base16/nord.yaml"  a base16 scheme
//     :cells 18                                 sc2's font size, which sizes cells and so buttons
//     :font "/usr/share/fonts/..."              the font glyph images take; they fill their cells
//     :icons Adwaita                            the icon theme items take their icons from
// Found in the config home, else where the distro ships it. A key it lacks takes the built-in
// global.conf's, and the app says which on stdout when it starts. sc2 takes the scheme too, for
// the background past the last cell. When the scheme cannot be read the app follows the host's
// palette. The folders of the config, the files it takes from and the
// scheme are watched, and a change reloads.
Theme :: struct {
    app:      ^App,
    app_id:   string,
    palette:  [16]u32,  // RGBA, base00 to base0F
    themed:   bool,
    scheme:   string,   // the base16 file
    size:     u16,
    font:     string,
    watch:    Watch,
    built_in: ^forms.File,
    missing:  bit_set[Look_Key],  // the keys the last load took built in
}

Look_Key :: enum {
    THEME,
    CELLS,
    FONT,
    ICONS,
}

LOOK_NAMES := [Look_Key]cstring {
    .THEME = "theme",
    .CELLS = "cells",
    .FONT  = "font",
    .ICONS = "icons",
}

theme_open :: proc(theme: ^Theme, app: ^App) {
    app_id := app.app_id
    theme.app, theme.app_id = app, app_id
    theme.built_in = forms.read_text("the built-in global.conf", LOOK_BUILT_IN)
    watch_open(&theme.watch)
    path := fmt.tprintf("%s/%s", config_home(), app.config_path)
    config_write(app, path)
    watch_add(&theme.watch, filepath.dir(path))
    theme_load(theme)
    for key in theme.missing {
        name := LOOK_NAMES[key]
        fmt.printfln("%s: no :%s in %s, so %s, from the built-in global.conf", app_id, name, app.config_path, forms.find_text(theme.built_in, name))
    }
}

// The config at path, made from the built-in one when missing. Delete it to get the built-in one
// back.
config_write :: proc(app: ^App, path: string) {
    if app.config_built_in == "" || os.exists(path) {
        return
    }
    os.make_directory_all(filepath.dir(path))
    if file_replace_with_string(path, app.config_built_in) != nil {
        fmt.eprintfln("%s: cannot write the default config to %s", app.app_id, path)
    }
}

// $XDG_DATA_HOME, else ~/.local/share. Temp-allocated.
data_home :: proc() -> string {
    data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
    if data != "" {
        return data
    }
    return strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.local/share"}, context.temp_allocator)
}

config_home :: proc() -> string {
    config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
    if config != "" {
        return config
    }
    return strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.config"}, context.temp_allocator)
}

// $XDG_CONFIG_HOME/<config_path> first, then each of $XDG_DATA_DIRS, where a distro ships the
// default. "" when there is none.
config_find :: proc(config_path: string) -> string {
    data := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
    for directory in strings.split(strings.concatenate({config_home(), ":", data != "" ? data : "/usr/local/share:/usr/share"}, context.temp_allocator), ":", context.temp_allocator) {
        path := strings.concatenate({directory, "/", config_path}, context.temp_allocator)
        if directory != "" && os.exists(path) {
            return path
        }
    }
    return ""
}

// Reloads when the watcher saw a change since the last tick.
theme_take :: proc(theme: ^Theme) {
    if watch_take(&theme.watch) {
        theme_load(theme)
    }
}

theme_load :: proc(theme: ^Theme) {
    path := config_find(theme.app.config_path)
    file := forms.read(strings.clone_to_cstring(path, context.temp_allocator))
    defer forms.close(file)
    if problem := forms.problem(file); path != "" && problem != nil {
        fmt.eprintfln("%s: %s", theme.app_id, problem)
    }
    for index: u32 = 0; path != "" && forms.source(file, index) != nil; index += 1 {
        watch_add(&theme.watch, filepath.dir(string(forms.source(file, index))))
    }
    theme.missing = {}
    look_value :: proc(theme: ^Theme, file: ^forms.File, key: Look_Key) -> ^forms.Value {
        if value := forms.find(file, LOOK_NAMES[key]); value != nil {
            return value
        }
        theme.missing += {key}
        return forms.find(theme.built_in, LOOK_NAMES[key])
    }
    look :: proc(theme: ^Theme, file: ^forms.File, key: Look_Key) -> string {
        value := look_value(theme, file, key)
        return value != nil && value.type != forms.LIST ? string(value.text) : ""
    }
    delete(theme.scheme)
    theme.scheme = strings.clone(look(theme, file, .THEME))
    watch_add(&theme.watch, filepath.dir(theme.scheme))
    theme.themed = base16.read(strings.clone_to_cstring(theme.scheme, context.temp_allocator), &theme.palette)
    size: i64
    if !forms.integer_clamped(look_value(theme, file, .CELLS), 6, 200, &size) {
        forms.integer_clamped(forms.find(theme.built_in, LOOK_NAMES[.CELLS]), 6, 200, &size)
    }
    theme.size = u16(size)
    delete(theme.font)
    theme.font = strings.clone(look(theme, file, .FONT))
    icons.theme(strings.clone_to_cstring(look(theme, file, .ICONS), context.temp_allocator))
    if theme.app.config != nil {
        theme.app.config(theme.app, file)
    }
}

// The colors the app draws in, RGBA in base16 order: the scheme's, else the host's.
palette :: proc(app: ^App) -> [16]u32 {
    theme := &container_of(app.ctx, State, "ctx").theme
    return theme.themed ? theme.palette : app.screen.host_palette
}

// A color along the scheme's accents, base08 red to base0E purple: numerator over denominator
// of the way.
accent :: proc(app: ^App, numerator, denominator: int) -> u32 {
    colors := palette(app)
    scaled := clamp(numerator * 6 * 256 / max(denominator, 1), 0, 6 * 256)
    low := min(scaled / 256, 5)
    return shapes.mix(colors[8 + low], colors[9 + low], i32(scaled - low * 256), 256)
}

color :: proc(word: u32) -> mu.Color {
    return {u8(word >> 24), u8(word >> 16), u8(word >> 8), u8(word)}
}

// Base16's roles: 00 the background, 01 bars and popups, 02 selections, 03 the selected entry,
// 05 the text, 06 bright text.
colors_from_palette :: proc(ctx: ^mu.Context, palette: [16]u32) {
    ctx.style.colors = {
        .TEXT         = color(palette[5]),
        .SELECTION_BG = color(palette[2]),
        .BORDER       = {},  // borders are drawn in pixels
        .WINDOW_BG    = color(palette[0]),
        .TITLE_BG     = color(palette[1]),
        .TITLE_TEXT   = color(palette[6]),
        .PANEL_BG     = {},
        .BUTTON       = color(palette[2]),
        .BUTTON_HOVER = color(palette[3]),
        .BUTTON_FOCUS = color(palette[3]),
        .BASE         = color(palette[1]),
        .BASE_HOVER   = color(palette[2]),
        .BASE_FOCUS   = color(palette[2]),
        .SCROLL_BASE  = color(palette[1]),
        .SCROLL_THUMB = color(palette[3]),
    }
}
