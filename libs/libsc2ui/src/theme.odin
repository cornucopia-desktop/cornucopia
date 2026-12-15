package ui

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import forms "../../../vendor/forms/libforms/src"
import raster "libs:libraster/src"
import shapes "libs:libshapes/src"
import mu "../../../vendor/microui"

// cornucopia's global.conf: the look when the app's config gives none, as when the user has no
// ~/.config/cornucopia/global.conf for its from to read.
LOOK_BUILT_IN :: #load("../../../global.conf", cstring)

// The app's config, at its config_path. Each value is taken from the first form that has its key:
//     :icons Adwaita                            the icon theme items take their icons from
// Found in the config home, else where the distro ships it. A key it lacks takes the built-in
// global.conf's, and the app says which on stdout when it starts. The colors, the font and the
// cell size are the host's. The folders of the config and the files it takes from are
// watched, and a change reloads.
Theme :: struct {
    app:      ^App,
    app_id:   string,
    watch:    Watch,
    built_in: ^forms.File,
    missing:  bit_set[Look_Key],  // the keys the last load took built in
}

Look_Key :: enum {
    ICONS,
}

LOOK_NAMES := [Look_Key]cstring {
    .ICONS = "icons",
}

theme_open :: proc(theme: ^Theme, app: ^App) {
    app_id := app.app_id
    theme.app, theme.app_id = app, app_id
    theme.built_in = forms.read_text("the built-in global.conf", LOOK_BUILT_IN)
    watch_open(&theme.watch)
    path := path_expand(fmt.tprintf("~/.config/%s", app.config_path))
    config_write(app, path)
    watch_add(&theme.watch, filepath.dir(path))
    theme_load(theme)
    for key in theme.missing {
        name := LOOK_NAMES[key]
        fmt.printfln("%s: no :%s in %s, so %s, from the built-in global.conf", app_id, name, app.config_path, forms.find_text(theme.built_in, name))
    }
}

theme_close :: proc(theme: ^Theme) {
    watch_close(&theme.watch)
    forms.close(theme.built_in)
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

// A ~/ path as forms takes one: ~/.config/, ~/.local/share/, ~/.local/state/ and ~/.cache/ follow
// their XDG variables. Temp-allocated; ok is false with no HOME, or past PATH_EXPANDED_CAPACITY.
path_expand :: proc(path: string) -> (expanded: string, ok: bool) #optional_ok {
    // (hole cstring-buffer :tags (memory ui) :sev polish) a fixed-size PATH_EXPANDED_CAPACITY buffer taken from temp; a [PATH_EXPANDED_CAPACITY]u8 on the stack.
    buffer := make([]u8, PATH_EXPANDED_CAPACITY, context.temp_allocator)
    if !forms.path(strings.clone_to_cstring(path, context.temp_allocator), raw_data(buffer), uint(len(buffer))) {
        return "", false
    }
    return string(cstring(raw_data(buffer))), true
}

PATH_EXPANDED_CAPACITY :: 4096

// ~/.config/<config_path> first, then each of $XDG_DATA_DIRS, where a distro ships the default.
// "" when there is none.
config_find :: proc(config_path: string) -> string {
    if path, ok := path_expand(fmt.tprintf("~/.config/%s", config_path)); ok && os.exists(path) {
        return path
    }
    for folder in system_data_folders() {
        path := strings.concatenate({folder, "/", config_path}, context.temp_allocator)
        if os.exists(path) {
            return path
        }
    }
    return ""
}

// Each of $XDG_DATA_DIRS, else the spec's /usr/local/share and /usr/share. Temp-allocated.
system_data_folders :: proc() -> []string {
    data := os.get_env("XDG_DATA_DIRS", context.temp_allocator)
    folders := make([dynamic]string, context.temp_allocator)
    for folder in strings.split(data != "" ? data : "/usr/local/share:/usr/share", ":", context.temp_allocator) {
        if folder != "" {
            append(&folders, folder)
        }
    }
    return folders[:]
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
    raster.icon_theme(strings.clone_to_cstring(look(theme, file, .ICONS), context.temp_allocator))
    if theme.app.config != nil {
        theme.app.config(theme.app, file)
    }
}

// The colors the app draws in, RGBA in base16 order: the host's.
palette :: proc(app: ^App) -> [16]u32 {
    return app.screen.host_palette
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
