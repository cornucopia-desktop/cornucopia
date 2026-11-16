// One glyph to coverage pixels through FreeType, so the Odin side binds one function and none of
// FreeType's structs.
#include <stdint.h>
#include <string.h>

#include <ft2build.h>
#include FT_FREETYPE_H

static FT_Library library;
static FT_Face face;
static char face_path[512];

static bool face_load(const char *path) {
    if (face && strcmp(path, face_path) == 0)
        return true;
    if (!library && FT_Init_FreeType(&library))
        return false;
    if (face)
        FT_Done_Face(face);
    face = nullptr;
    if (strlen(path) >= sizeof face_path || FT_New_Face(library, path, 0, &face))
        return false;
    strcpy(face_path, path);
    return true;
}

// Renders codepoint as large as fits width by height, centred on its ink: one coverage byte per
// pixel, written over coverage. False when the font or the glyph is missing.
bool sc2ui_glyph(const char *path, uint32_t codepoint, int width, int height, uint8_t *coverage) {
    if (!face_load(path) || !FT_Get_Char_Index(face, codepoint))
        return false;
    // Size by height, then shrink once if the ink is wider or taller than the box.
    FT_UInt size = (FT_UInt)height;
    for (int attempt = 0; attempt < 2; attempt++) {
        if (FT_Set_Pixel_Sizes(face, 0, size) || FT_Load_Char(face, codepoint, FT_LOAD_RENDER))
            return false;
        FT_Bitmap *bitmap = &face->glyph->bitmap;
        int ink_width = (int)bitmap->width, ink_height = (int)bitmap->rows;
        if (ink_width <= width && ink_height <= height)
            break;
        int by_width = (int)size * width / (ink_width ? ink_width : 1);
        int by_height = (int)size * height / (ink_height ? ink_height : 1);
        size = (FT_UInt)(by_width < by_height ? by_width : by_height);
        if (size == 0)
            return false;
    }
    FT_Bitmap *bitmap = &face->glyph->bitmap;
    int left = (width - (int)bitmap->width) / 2, top = (height - (int)bitmap->rows) / 2;
    for (int row = 0; row < (int)bitmap->rows; row++)
        for (int column = 0; column < (int)bitmap->width; column++) {
            int x = left + column, y = top + row;
            if (x >= 0 && x < width && y >= 0 && y < height)
                coverage[y * width + x] = bitmap->buffer[row * bitmap->pitch + column];
        }
    return true;
}
