// Binding for shapes.h.
package shapes

foreign import library "../build/libshapes.a"

Box :: struct {
    top, bottom, border: u32,  // 0xRRGGBBAA
}

@(default_calling_convention = "c", link_prefix = "shapes_")
foreign library {
    mix :: proc(first, second: u32, numerator, denominator: i32) -> u32 ---
    line :: proc(cell_height: i32) -> i32 ---
    button :: proc(color, text: u32) -> Box ---
    lit :: proc(color, text: u32) -> Box ---
    colored :: proc(color: u32) -> Box ---
    field :: proc(color, text, window: u32) -> Box ---
    panel :: proc(color, text: u32) -> Box ---
    box_pixel :: proc(box: Box, width, height, line, column, row: i32, color: ^u32) -> bool ---
    shadow_pixel :: proc(height, row: i32, near_top: bool, color: ^u32) -> bool ---
}
