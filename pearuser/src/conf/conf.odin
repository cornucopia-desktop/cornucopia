// A .conf file as top-level pieces: forms to edit, broken pieces as raw text (ws.md decision 16).
package conf

import ui "../../../libsc2ui/src"

Piece_Kind :: enum {
    Form,
    Broken,
}

Piece :: struct {
    kind:    Piece_Kind,
    bytes:   string,  // as read, written back unless edited
    problem: string,  // Broken only
}

Conf :: struct {
    path:   string,
    pieces: [dynamic]Piece,
}

// (hole conf-cut :tags pearuser :sev gap) a .conf is not cut into pieces; nothing votes, so no file is judged fig forms.
cut :: proc(bytes: string) -> [dynamic]Piece {
    return nil
}

// (hole conf-view :tags pearuser :sev gap :needs (conf-cut)) a fig .conf shows nothing; pieces are not drawn or edited, and a broken file saves.
draw :: proc(app: ^ui.App, conf: ^Conf) {
}
