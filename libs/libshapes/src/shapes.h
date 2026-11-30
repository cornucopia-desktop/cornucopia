// libshapes: the shapes cornucopia draws, so sc2 apps (through libsc2ui) and oranger look alike. Colors
// are 0xRRGGBBAA. A box is a vertical gradient from top to bottom, a border line pixels wide, and
// its corners cut: where a side's border meets an end's, nothing is drawn.
#ifndef SHAPES_H
#define SHAPES_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct shapes_box shapes_box;
struct shapes_box {
    uint32_t top, bottom, border;
};

// first, part of the way to second: numerator over denominator.
uint32_t   shapes_mix(uint32_t first, uint32_t second, int32_t numerator, int32_t denominator);
// A box's border width for a cell height, both in pixels.
int32_t    shapes_line(int32_t cell_height);
// A button of color with text on it: its top and border lean toward the text color, which stands
// out from the background in any theme.
shapes_box shapes_button(uint32_t color, uint32_t text);
// A button that is on: the text color fills it.
shapes_box shapes_lit(uint32_t color, uint32_t text);
// A button in its own color, not the theme's: color at the top, darker to the bottom.
shapes_box shapes_colored(uint32_t color);
// An input on a window: its top leans toward the window color, so it looks sunken.
shapes_box shapes_field(uint32_t color, uint32_t text, uint32_t window);
// A panel over other things, as a popup is: color all the way down, its border toward the text.
shapes_box shapes_panel(uint32_t color, uint32_t text);
// The pixel at column, row of a box width by height: true with its color, false at a cut corner.
bool       shapes_box_pixel(shapes_box box, int32_t width, int32_t height, int32_t line, int32_t column, int32_t row,
                            uint32_t *color);
// The pixel at row of a shadow height pixels tall, cast on the cells beside a panel: true and dark
// over the half nearest it, false beyond. near_top: the panel is above the shadow.
bool       shapes_shadow_pixel(int32_t height, int32_t row, bool near_top, uint32_t *color);

#ifdef __cplusplus
}
#endif

#endif
