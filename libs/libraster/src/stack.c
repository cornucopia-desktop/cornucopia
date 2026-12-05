#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "nanosvg.h"
#include "nanosvgrast.h"

#include "common.h"

// Strokes on a 6 by 10 grid, drawn with round ends; a digit's index is its value, then +.
static const char *const strokes[] = {
    "M3,0.8 C1.2,0.8 1,3 1,5 C1,7 1.2,9.2 3,9.2 C4.8,9.2 5,7 5,5 C5,3 4.8,0.8 3,0.8 Z",
    "M1.6,2.4 L3.4,0.8 L3.4,9.2",
    "M1.2,2.6 C1.4,1.3 2.2,0.8 3.1,0.8 C4.2,0.8 4.9,1.6 4.9,2.7 C4.9,4.4 2.8,5.8 1.1,9.2 L5,9.2",
    "M1.2,1.8 C1.8,1.1 2.4,0.8 3.1,0.8 C4.2,0.8 4.9,1.5 4.9,2.6 C4.9,3.8 4,4.7 2.6,4.7 C4.1,4.7 5.1,5.6 5.1,7 "
    "C5.1,8.4 4.1,9.2 3,9.2 C2.2,9.2 1.5,8.9 1,8.2",
    "M4.1,9.2 L4.1,0.8 L0.9,6.6 L5.3,6.6",
    "M4.8,0.8 L1.7,0.8 L1.3,4.6 C1.9,4.1 2.5,3.9 3.1,3.9 C4.3,3.9 5.1,4.9 5.1,6.5 C5.1,8.2 4.2,9.2 2.9,9.2 "
    "C2.1,9.2 1.5,8.9 1,8.3",
    "M4.6,1.2 C4.2,0.9 3.7,0.8 3.2,0.8 C1.8,0.8 1,2.6 1,5.2 C1,7.8 1.7,9.2 3,9.2 C4.3,9.2 5,8.1 5,6.6 "
    "C5,5.1 4.2,4.2 3,4.2 C2,4.2 1.3,4.9 1,5.6",
    "M0.9,0.8 L5.1,0.8 L2.4,9.2",
    "M3,4.7 C1.9,4.7 1.2,4 1.2,2.8 C1.2,1.6 1.9,0.8 3,0.8 C4.1,0.8 4.8,1.6 4.8,2.8 C4.8,4 4.1,4.7 3,4.7 "
    "C1.8,4.7 1,5.6 1,6.9 C1,8.3 1.8,9.2 3,9.2 C4.2,9.2 5,8.3 5,6.9 C5,5.6 4.2,4.7 3,4.7 Z",
    "M1.4,8.8 C1.8,9.1 2.3,9.2 2.8,9.2 C4.2,9.2 5,7.4 5,4.8 C5,2.2 4.3,0.8 3,0.8 C1.7,0.8 1,1.9 1,3.4 "
    "C1,4.9 1.8,5.8 3,5.8 C4,5.8 4.7,5.1 5,4.4",
    "M1,5 L5,5 M3,3 L3,7",
};

enum { SHOWN_COUNT_MAXIMUM = 99999, ADVANCE = 6 };  // past it, the badge says 99999+

// source over target, both RGBA bytes, unpremultiplied.
static void over(uint8_t *target, const uint8_t *source) {
    uint32_t source_alpha = source[3], target_alpha = target[3] * (255 - source_alpha) / 255;
    uint32_t alpha = source_alpha + target_alpha;
    if (alpha == 0)
        return;
    for (int channel = 0; channel < 3; channel++)
        target[channel] = (uint8_t)((source[channel] * source_alpha + target[channel] * target_alpha) / alpha);
    target[3] = (uint8_t)alpha;
}

// image fitted inside box by box, its top left at left, top of stack.
static bool image_place(raster_image *stack, const raster_image *image, int box, int left, int top) {
    int width, height;
    image_fit(image->width, image->height, box, &width, &height);
    uint8_t *fitted = malloc((size_t)width * height * 4);
    if (!fitted)
        return false;
    image_scale((const unsigned char *)image->pixels, image->width, image->height, fitted, width, height);
    left += (box - width) / 2;
    top += (box - height) / 2;
    for (int row = 0; row < height; row++)
        for (int column = 0; column < width; column++)
            over((uint8_t *)&stack->pixels[(top + row) * stack->width + left + column], &fitted[(row * width + column) * 4]);
    free(fitted);
    return true;
}

// RGBA as an svg color and its opacity.
static int color_write(char *text, size_t room, const char *name, uint32_t color) {
    uint8_t *bytes = (uint8_t *)&color;
    return snprintf(text, room, " %s=\"#%02x%02x%02x\" %s-opacity=\"%.3f\"", name, bytes[0], bytes[1], bytes[2], name,
                    bytes[3] / 255.0);
}

// count in a pill at the bottom right corner of stack, height tall.
static bool badge_place(raster_image *stack, int64_t count, uint32_t badge, uint32_t ink, int height) {
    char digits[16];
    int  length = count > SHOWN_COUNT_MAXIMUM ? snprintf(digits, sizeof digits, "%d+", SHOWN_COUNT_MAXIMUM)
                                              : snprintf(digits, sizeof digits, "%lld", (long long)count);
    float unit = height * 0.55f / 10;  // a digit's grid square
    float width = length * ADVANCE * unit + height * 0.55f;
    width = width > height ? width : height;
    if (width > stack->width)
        return false;
    char svg[4096];
    int  written = snprintf(svg, sizeof svg, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\">",
                            stack->width, stack->height);
    float left = stack->width - width, top = stack->height - height;
    written += snprintf(svg + written, sizeof svg - written, "<rect x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%d\" rx=\"%.2f\"",
                        left, top, width, height, height / 2.0f);
    written += color_write(svg + written, sizeof svg - written, "fill", badge);
    written += snprintf(svg + written, sizeof svg - written, "/><g transform=\"translate(%.2f %.2f) scale(%.4f)\" fill=\"none\"",
                        left + (width - length * ADVANCE * unit) / 2, top + (height - 10 * unit) / 2, unit);
    written += color_write(svg + written, sizeof svg - written, "stroke", ink);
    written += snprintf(svg + written, sizeof svg - written, " stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\">");
    for (int index = 0; index < length; index++) {
        int stroke = digits[index] == '+' ? 10 : digits[index] - '0';
        written += snprintf(svg + written, sizeof svg - written, "<path transform=\"translate(%d 0)\" d=\"%s\"/>",
                            index * ADVANCE, strokes[stroke]);
    }
    written += snprintf(svg + written, sizeof svg - written, "</g></svg>");
    if (written <= 0 || (size_t)written >= sizeof svg)
        return false;
    NSVGimage *image = nsvgParse(svg, "px", 96);  // parses in place
    NSVGrasterizer *rasterizer = nsvgCreateRasterizer();
    uint8_t *drawn = calloc((size_t)stack->width * stack->height, 4);
    bool ok = image && rasterizer && drawn;
    if (ok) {
        nsvgRasterize(rasterizer, image, 0, 0, 1, drawn, stack->width, stack->height, stack->width * 4);
        for (int index = 0; index < stack->width * stack->height; index++)
            over((uint8_t *)&stack->pixels[index], &drawn[index * 4]);
    }
    free(drawn);
    nsvgDeleteRasterizer(rasterizer);
    nsvgDelete(image);
    return ok;
}

bool raster_stack(const raster_image *images, int32_t image_count, int64_t count, uint32_t badge, uint32_t ink,
                  int32_t size, raster_image *stack) {
    if (!images || image_count < 1 || count < image_count || size < RASTER_STACK_SIZE_MINIMUM
        || size > RASTER_STACK_SIZE_MAXIMUM)
        return false;
    int shown = image_count < RASTER_STACK_SHOWN ? image_count : RASTER_STACK_SHOWN;
    for (int index = 0; index < shown; index++)
        if (!images[index].pixels || images[index].width < 1 || images[index].height < 1)
            return false;
    *stack = (raster_image){size, size, calloc((size_t)size * size, 4)};
    if (!stack->pixels)
        return false;
    int step = size / 8, box = count > 1 ? size - step * (RASTER_STACK_SHOWN - 1) : size;
    bool ok = true;
    for (int index = shown - 1; index >= 0 && ok; index--)
        ok = image_place(stack, &images[index], box, index * step, index * step);
    if (ok && count > 1)
        ok = badge_place(stack, count, badge, ink, size * 2 / 5);
    if (!ok)
        raster_free(stack);
    return ok;
}
