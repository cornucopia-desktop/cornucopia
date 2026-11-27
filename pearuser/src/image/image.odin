package image

import ui "../../../libsc2ui/src"

Image :: struct {
    path:          string,
    width, height: int,
    pixels:        [dynamic]u8,  // RGBA
}

// (hole image-view :tags pearuser :sev gap) an image is not decoded or drawn.
draw :: proc(app: ^ui.App, image: ^Image) {
}

// Lines carry an image as PAM, encoded to the file's own format only on save.
// (hole image-pam :tags pearuser :sev gap :needs (image-view)) an image cannot be a line's source or sink.
pam_write :: proc(image: ^Image) -> []u8 {
    return nil
}

pam_read :: proc(image: ^Image, pam: []u8) -> (ok: bool) {
    return false
}
