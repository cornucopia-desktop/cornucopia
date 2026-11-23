package ui

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import base16 "../libbase16"
import forms "../libforms"
import icons "../libicons"
import mu "../vendor/microui"

THEME_DEFAULT :: "/usr/share/fig/base16/gruvbox-dark.yaml"

// The app's <app_id>.conf. Each value is taken from the first form that has its key:
//     :theme "/usr/share/fig/base16/nord.yaml"  a base16 scheme; THEME_DEFAULT when none
//     :cells 18                                 sc2's font size, which sizes cells and so buttons
//     :font "/usr/share/fonts/..."              the font glyph images take; they fill their cells
//     :icons Adwaita                            the icon theme items take their icons from
// Found in the config home, else where the distro ships it. When the scheme cannot be read the app
// follows the host's palette. The folders of the config, the files it takes from and the scheme
// are watched, and a change reloads.
Theme :: struct {
    app_id:  string,
    palette: [16]u32,  // RGBA, base00 to base0F
    themed:  bool,
    size:    u16,  // 0 for the host's
    font:    string,  // "" for the app's
    watch:   Watch,
}

theme_open :: proc(theme: ^Theme, app_id: string) {
    theme.app_id = app_id
    watch_open(&theme.watch)
    watch_add(&theme.watch, fmt.tprintf("%s/%s", config_home(), app_id))
    theme_load(theme)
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
    if watch_take(&theme.watch) {
        theme_load(theme)
    }
}

theme_load :: proc(theme: ^Theme) {
    path := config_find(theme.app_id, fmt.tprintf("%s.conf", theme.app_id))
    file := forms.read(strings.clone_to_cstring(path, context.temp_allocator))
    defer forms.close(file)
    if problem := forms.problem(file); path != "" && problem != nil {
        fmt.eprintfln("%s: %s", theme.app_id, problem)
    }
    for index: u32 = 0; path != "" && forms.source(file, index) != nil; index += 1 {
        watch_add(&theme.watch, filepath.dir(string(forms.source(file, index))))
    }
    scheme := string(forms.find_text(file, "theme"))
    scheme = scheme != "" ? scheme : THEME_DEFAULT
    watch_add(&theme.watch, filepath.dir(scheme))
    theme.themed = base16.read(strings.clone_to_cstring(scheme, context.temp_allocator), &theme.palette)
    size, _ := strconv.parse_int(string(forms.find_text(file, "cells")))
    theme.size = u16(clamp(size, 0, 200))
    delete(theme.font)
    theme.font = strings.clone(string(forms.find_text(file, "font")))
    icons.theme(forms.find_text(file, "icons"))
}

// Base16's roles: 00 the background, 01 bars and popups, 02 selections, 03 the selected entry,
// 05 the text, 06 bright text.
colors_from_palette :: proc(ctx: ^mu.Context, palette: [16]u32) {
    color :: proc(word: u32) -> mu.Color {
        return {u8(word >> 24), u8(word >> 16), u8(word >> 8), u8(word)}
    }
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
