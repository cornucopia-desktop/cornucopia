// bakefont TTF HEIGHT OUTPUT: a console font (PSF2) of 256 glyphs. With more, the console has 8 colors, not 16.
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

enum { GLYPHS = 256, INK = 112 };  // INK: the coverage, of 255, that lights a pixel
static const struct { int first, last; } ranges[] = {
    {0xA0, 0xFF}, {0x2022, 0x2022}, {0x2026, 0x2026}, {0x2013, 0x2014}, {0x2018, 0x2019}, {0x201C, 0x201D},
    {0x2190, 0x2193}, {0x2500, 0x2500}, {0x2502, 0x2502}, {0x250C, 0x250C}, {0x2510, 0x2510}, {0x2514, 0x2514},
    {0x2518, 0x2518}, {0x251C, 0x251C}, {0x2524, 0x2524}, {0x252C, 0x252C}, {0x2534, 0x2534}, {0x253C, 0x253C},
    {0x256D, 0x2570}, {0x2580, 0x2580}, {0x2584, 0x2584}, {0x2588, 0x2588}, {0x258C, 0x258C}, {0x2590, 0x2593},
    {0x2596, 0x259F}, {0x2713, 0x2713}, {0x2717, 0x2717},
};

static int utf8(int c, unsigned char *out) {
    if (c < 0x80) return out[0] = c, 1;
    if (c < 0x800) return out[0] = 0xC0 | c >> 6, out[1] = 0x80 | (c & 63), 2;
    return out[0] = 0xE0 | c >> 12, out[1] = 0x80 | (c >> 6 & 63), out[2] = 0x80 | (c & 63), 3;
}

typedef struct {
    stbtt_fontinfo font;
    float          across, down;  // font units to pixels
    int            width, height, stride, baseline;
} Cell;

// Sets the pixels of point in bits, one glyph's rows.
static void glyph_draw(const Cell *cell, int point, unsigned char *bits) {
    int left, top, right, bottom;
    stbtt_GetCodepointBitmapBox(&cell->font, point, cell->across, cell->down, &left, &top, &right, &bottom);
    int width = right - left, height = bottom - top;
    unsigned char *ink = calloc(width + 1, height + 1);
    stbtt_MakeCodepointBitmap(&cell->font, ink, width, height, width, cell->across, cell->down, point);
    top += cell->baseline;
    for (int y = 0; y < height; y++)
        for (int x = 0; x < width; x++) {
            int column = x + left, row = y + top;
            bool inside = column >= 0 && row >= 0 && column < cell->width && row < cell->height;
            if (inside && ink[y * width + x] >= INK)
                bits[row * cell->stride + column / 8] |= 0x80 >> column % 8;
        }
    free(ink);
}

static int fail(const char *what) {
    fprintf(stderr, "bakefont: %s\n", what);
    return EXIT_FAILURE;
}

int main(int count, char **arguments) {
    if (count != 4) return fail("usage: bakefont TTF HEIGHT OUTPUT");
    FILE *file = fopen(arguments[1], "rb");
    static unsigned char ttf[32 << 20];
    if (!file || !fread(ttf, 1, sizeof ttf, file)) return fail("cannot read the font");
    Cell cell = {0};
    if (!stbtt_InitFont(&cell.font, ttf, 0)) return fail("not a TrueType font");
    int height = atoi(arguments[2]), ascent, descent, gap, advance, bearing;
    stbtt_GetFontVMetrics(&cell.font, &ascent, &descent, &gap);
    stbtt_GetCodepointHMetrics(&cell.font, 'M', &advance, &bearing);
    cell.height = height;
    cell.down = (float)height / (ascent - descent);
    cell.width = lroundf(advance * cell.down);
    cell.across = (float)cell.width / advance;
    cell.stride = (cell.width + 7) / 8;
    cell.baseline = lroundf(ascent * cell.down);

    int points[GLYPHS] = {0}, next = 1;
    for (int c = ' '; c < 0x7F; c++) points[c] = c;
    for (size_t r = 0; r < sizeof ranges / sizeof *ranges; r++)
        for (int c = ranges[r].first; c <= ranges[r].last; c++) {
            if (!stbtt_FindGlyphIndex(&cell.font, c)) return fprintf(stderr, "bakefont: %s has no U+%04X\n", arguments[1], c), 1;
            while (next < GLYPHS && points[next]) next++;
            if (next == GLYPHS) return fail("more than 256 glyphs");
            points[next] = c;
        }
    int size = cell.stride * height;  // bytes of a glyph
    unsigned char *bits = calloc(GLYPHS, size);
    for (int g = 0; g < GLYPHS; g++)
        if (points[g]) glyph_draw(&cell, points[g], bits + g * size);
    file = fopen(arguments[3], "wb");
    if (!file) return fail("cannot write the output");
    unsigned header[] = {0x864AB572, 0, 32, 1, GLYPHS, size, height, cell.width};
    fwrite(header, sizeof header, 1, file);
    fwrite(bits, size, GLYPHS, file);
    for (int g = 0; g < GLYPHS; g++) {
        unsigned char text[4];
        if (points[g]) fwrite(text, 1, utf8(points[g], text), file);
        fputc(0xFF, file);
    }
    int failed = ferror(file);
    return fclose(file) || failed ? fail("cannot write the output") : EXIT_SUCCESS;
}
