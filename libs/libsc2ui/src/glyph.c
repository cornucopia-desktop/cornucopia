// One glyph to coverage pixels through FreeType, so the Odin side binds one function and none of
// FreeType's structs.
#include <stdint.h>
#include <string.h>

#include <ft2build.h>
#include FT_FREETYPE_H

// sc2's built-in Go Mono, for when sc2 draws its cells in it.
static const unsigned char built_in_font[] = {
#embed "go-mono.ttf"
};

static FT_Library library;
static FT_Face face;
static enum { FACE_NONE, FACE_BUILT_IN, FACE_FILE } face_kind;
static char face_path[512];  // FACE_FILE's

static bool face_replace(void) {
    if (!library && FT_Init_FreeType(&library))
        return false;
    if (face_kind != FACE_NONE)
        FT_Done_Face(face);
    face = nullptr;
    face_kind = FACE_NONE;
    return true;
}

static bool face_load(const char *path) {
    if (face_kind == FACE_FILE && strcmp(path, face_path) == 0)
        return true;
    if (strlen(path) >= sizeof face_path || !face_replace() || FT_New_Face(library, path, 0, &face))
        return false;
    face_kind = FACE_FILE;
    strcpy(face_path, path);
    return true;
}

static bool face_load_built_in(void) {
    if (face_kind == FACE_BUILT_IN)
        return true;
    if (!face_replace() || FT_New_Memory_Face(library, built_in_font, sizeof built_in_font, 0, &face))
        return false;
    face_kind = FACE_BUILT_IN;
    return true;
}

static FT_Bitmap *rendered(uint32_t codepoint, FT_UInt size) {
    if (FT_Set_Pixel_Sizes(face, 0, size) || FT_Load_Char(face, codepoint, FT_LOAD_RENDER))
        return nullptr;
    return &face->glyph->bitmap;
}

static bool inked(const FT_Bitmap *bitmap, int column, int row) {
    return column >= 0 && row >= 0 && column < (int)bitmap->width && row < (int)bitmap->rows &&
           bitmap->buffer[row * bitmap->pitch + column] >= 128;
}

// How much of the ink is inside the glyph rather than at its edge, in thirds: 0 for strokes, 2 for
// a solid shape, which looks larger than strokes of the same size.
static int solidity(const FT_Bitmap *bitmap) {
    int ink = 0, interior = 0;
    for (int row = 0; row < (int)bitmap->rows; row++)
        for (int column = 0; column < (int)bitmap->width; column++) {
            if (!inked(bitmap, column, row))
                continue;
            ink++;
            interior += inked(bitmap, column - 1, row) && inked(bitmap, column + 1, row) &&
                        inked(bitmap, column, row - 1) && inked(bitmap, column, row + 1);
        }
    return interior * 3 > ink * 2 ? 2 : interior * 3 > ink ? 1 : 0;
}

static bool fits(const FT_Bitmap *bitmap, int width, int height) {
    return bitmap && (int)bitmap->width <= width && (int)bitmap->rows <= height;
}

// Renders codepoint on a box width by height whose border is line pixels wide: its ink as large as
// fits inside the border and a padding of one to three border widths, the more the solider, and
// centred. One coverage byte per pixel of the box, written over coverage. False when the font or
// the glyph is missing.
static bool glyph_draw(uint32_t codepoint, int width, int height, int line, uint8_t *coverage) {
    if (!FT_Get_Char_Index(face, codepoint))
        return false;
    FT_Bitmap *bitmap = rendered(codepoint, (FT_UInt)height);
    if (!bitmap || !bitmap->width || !bitmap->rows)
        return false;
    int margin = line * (2 + solidity(bitmap));
    int inner_width = width - margin * 2, inner_height = height - margin * 2;
    if (inner_width <= 0 || inner_height <= 0)
        return false;
    // A guess scaled from the first ink, then down until the ink fits and up while it still does.
    double by_width = (double)inner_width / bitmap->width, by_height = (double)inner_height / bitmap->rows;
    FT_UInt size = (FT_UInt)(height * (by_width < by_height ? by_width : by_height));
    while (size > 1 && !fits(rendered(codepoint, size), inner_width, inner_height))
        size--;
    while (fits(rendered(codepoint, size + 1), inner_width, inner_height))
        size++;
    if (!fits(bitmap = rendered(codepoint, size), inner_width, inner_height))
        return false;
    memset(coverage, 0, (size_t)width * (size_t)height);
    int left = (width - (int)bitmap->width) / 2, top = (height - (int)bitmap->rows) / 2;
    for (int row = 0; row < (int)bitmap->rows; row++)
        for (int column = 0; column < (int)bitmap->width; column++)
            coverage[(top + row) * width + left + column] = bitmap->buffer[row * bitmap->pitch + column];
    return true;
}

bool sc2ui_glyph(const char *path, uint32_t codepoint, int width, int height, int line, uint8_t *coverage) {
    return face_load(path) && glyph_draw(codepoint, width, height, line, coverage);
}

bool sc2ui_glyph_built_in(uint32_t codepoint, int width, int height, int line, uint8_t *coverage) {
    return face_load_built_in() && glyph_draw(codepoint, width, height, line, coverage);
}
