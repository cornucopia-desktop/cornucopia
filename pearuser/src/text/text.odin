// Cursor, selection, undo and save: the thick core, copied from slopd's src/txt.
package text

import ui "../../../libsc2ui/src"

Text :: struct {
    path:  string,
    bytes: [dynamic]u8,
}

// (hole text-core :tags pearuser :sev gap) a text file shows nothing and takes no keys.
draw :: proc(app: ^ui.App, text: ^Text) {
}
