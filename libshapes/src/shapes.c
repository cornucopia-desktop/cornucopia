#include "shapes.h"

uint32_t shapes_mix(uint32_t first, uint32_t second, int32_t numerator, int32_t denominator) {
    uint32_t result = 0;
    for (uint32_t shift = 0; shift < 32; shift += 8) {
        int32_t from = (int32_t)(first >> shift & 0xff), to = (int32_t)(second >> shift & 0xff);
        result |= (uint32_t)(from + (to - from) * numerator / denominator) << shift;
    }
    return result;
}

int32_t shapes_line(int32_t cell_height) {
    return cell_height / 20 > 1 ? cell_height / 20 : 1;
}

shapes_box shapes_button(uint32_t color, uint32_t text) {
    return (shapes_box){.top = shapes_mix(color, text, 1, 4), .bottom = color, .border = shapes_mix(color, text, 1, 2)};
}

shapes_box shapes_lit(uint32_t color, uint32_t text) {
    return (shapes_box){.top = text, .bottom = shapes_mix(text, color, 1, 4), .border = text};
}

shapes_box shapes_colored(uint32_t color) {
    return (shapes_box){.top = color, .bottom = shapes_mix(color, 0x000000ff, 2, 5), .border = shapes_mix(color, 0x000000ff, 1, 2)};
}

shapes_box shapes_field(uint32_t color, uint32_t text, uint32_t window) {
    return (shapes_box){.top = shapes_mix(color, window, 1, 2), .bottom = color, .border = shapes_mix(color, text, 1, 3)};
}

shapes_box shapes_panel(uint32_t color, uint32_t text) {
    return (shapes_box){.top = color, .bottom = color, .border = shapes_mix(color, text, 1, 2)};
}

bool shapes_box_pixel(shapes_box box, int32_t width, int32_t height, int32_t line, int32_t column, int32_t row,
                      uint32_t *color) {
    bool side = column < line || column >= width - line;
    bool end = row < line || row >= height - line;
    if (side && end)
        return false;
    *color = side || end ? box.border : shapes_mix(box.top, box.bottom, row, height - 1 > 1 ? height - 1 : 1);
    return true;
}

bool shapes_shadow_pixel(int32_t height, int32_t row, bool near_top, uint32_t *color) {
    if (near_top ? row >= height / 2 : row < height - height / 2)
        return false;
    *color = 0x000000ff;
    return true;
}
