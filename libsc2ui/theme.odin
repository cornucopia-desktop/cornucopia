package ui

import mu "../vendor/microui"
import "sc2"

// (hole ui-theme :tags ui :sev gap) no helix TOML yet; the colors follow the host's palette.
// Base16 order: 0 background, 1 to 3 lighter backgrounds, 5 text, 6 bright text.
// Each control sits one step above what it sits on, so none blends into its background.
colors_from_palette :: proc(ctx: ^mu.Context, screen: ^sc2.Screen) {
    palette := screen.host_palette
    color := proc(word: u32) -> mu.Color {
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
        .BUTTON       = color(palette[2]),  // also the slider's thumb, so never BASE's color
        .BUTTON_HOVER = color(palette[3]),
        .BUTTON_FOCUS = color(palette[3]),
        .BASE         = color(palette[1]),
        .BASE_HOVER   = color(palette[2]),
        .BASE_FOCUS   = color(palette[2]),
        .SCROLL_BASE  = color(palette[1]),
        .SCROLL_THUMB = color(palette[3]),
    }
}
