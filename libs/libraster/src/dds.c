#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BCDEC_IMPLEMENTATION
#define BCDEC_STATIC
#include "bcdec.h"

#include "common.h"

// A DirectDraw Surface's first image: its top mip level, its first face or array slice.
// "DDS ", DDS_HEADER, DDS_HEADER_DXT10 when the four character code is DX10, then the data.

enum {
    HEADER_SIZE = 128,
    DX10_HEADER_SIZE = HEADER_SIZE + 20,
    SIDE_MAXIMUM = 16384,     // Direct3D's largest texture
    PIXELS_MAXIMUM = 1 << 26  // 256 MiB decoded
};

enum {
    FORMAT_ALPHA_PIXELS = 0x1,
    FORMAT_ALPHA = 0x2,
    FORMAT_FOUR_CHARACTER_CODE = 0x4,
    FORMAT_RGB = 0x40,
    FORMAT_LUMINANCE = 0x20000
};

typedef enum {
    KIND_BC1,
    KIND_BC2,
    KIND_BC3,
    KIND_BC4,
    KIND_BC5,
    KIND_BC6H_UNSIGNED,
    KIND_BC6H_SIGNED,
    KIND_BC7,
    KIND_MASKED,  // pixels of bits bits, each channel under its mask
} surface_kind;

typedef struct {
    surface_kind     kind;
    int      width, height;
    size_t   data_offset, data_size;
    uint32_t bits;
    uint32_t masks[4];  // red, green, blue, alpha; 0 for a channel it has none of
} surface_layout;

#define CODE(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)

static const struct {
    uint32_t code;
    surface_kind     kind;
} CODE_KINDS[] = {
    {CODE('D', 'X', 'T', '1'), KIND_BC1}, {CODE('D', 'X', 'T', '2'), KIND_BC2}, {CODE('D', 'X', 'T', '3'), KIND_BC2},
    {CODE('D', 'X', 'T', '4'), KIND_BC3}, {CODE('D', 'X', 'T', '5'), KIND_BC3}, {CODE('A', 'T', 'I', '1'), KIND_BC4},
    {CODE('B', 'C', '4', 'U'), KIND_BC4}, {CODE('A', 'T', 'I', '2'), KIND_BC5}, {CODE('B', 'C', '5', 'U'), KIND_BC5},
};

enum : uint32_t { RED = 0xff, GREEN = 0xff00, BLUE = 0xff0000, ALPHA = 0xff000000 };

// DXGI_FORMAT values; typeless taken as unsigned.
static const struct {
    uint32_t     format;
    surface_kind kind;
} BLOCK_FORMATS[] = {
    {70, KIND_BC1}, {71, KIND_BC1}, {72, KIND_BC1}, {73, KIND_BC2}, {74, KIND_BC2},
    {75, KIND_BC2}, {76, KIND_BC3}, {77, KIND_BC3}, {78, KIND_BC3}, {79, KIND_BC4},
    {80, KIND_BC4}, {82, KIND_BC5}, {83, KIND_BC5}, {94, KIND_BC6H_UNSIGNED},
    {95, KIND_BC6H_UNSIGNED}, {96, KIND_BC6H_SIGNED}, {97, KIND_BC7}, {98, KIND_BC7}, {99, KIND_BC7},
};

static const struct {
    uint32_t format;
    uint32_t masks[4];
} MASKED_FORMATS[] = {
    {27, {RED, GREEN, BLUE, ALPHA}}, {28, {RED, GREEN, BLUE, ALPHA}}, {29, {RED, GREEN, BLUE, ALPHA}},
    {87, {BLUE, GREEN, RED, ALPHA}}, {90, {BLUE, GREEN, RED, ALPHA}}, {91, {BLUE, GREEN, RED, ALPHA}},
    {88, {BLUE, GREEN, RED, 0}},     {92, {BLUE, GREEN, RED, 0}},     {93, {BLUE, GREEN, RED, 0}},
};

static uint32_t little_endian(const unsigned char *at) {
    return (uint32_t)at[0] | (uint32_t)at[1] << 8 | (uint32_t)at[2] << 16 | (uint32_t)at[3] << 24;
}

static bool code_kind(uint32_t code, surface_layout *layout) {
    for (size_t index = 0; index < sizeof CODE_KINDS / sizeof *CODE_KINDS; index++)
        if (CODE_KINDS[index].code == code) {
            layout->kind = CODE_KINDS[index].kind;
            return true;
        }
    return false;
}

static bool format_kind(uint32_t format, surface_layout *layout) {
    for (size_t index = 0; index < sizeof BLOCK_FORMATS / sizeof *BLOCK_FORMATS; index++)
        if (BLOCK_FORMATS[index].format == format) {
            layout->kind = BLOCK_FORMATS[index].kind;
            return true;
        }
    for (size_t index = 0; index < sizeof MASKED_FORMATS / sizeof *MASKED_FORMATS; index++)
        if (MASKED_FORMATS[index].format == format) {
            layout->kind = KIND_MASKED;
            layout->bits = 32;
            memcpy(layout->masks, MASKED_FORMATS[index].masks, sizeof layout->masks);
            return true;
        }
    return false;
}

static bool masked_read(const unsigned char *header, surface_layout *layout) {
    uint32_t flags = little_endian(header + 80);
    layout->kind = KIND_MASKED;
    layout->bits = little_endian(header + 88);
    for (int channel = 0; channel < 4; channel++)
        layout->masks[channel] = little_endian(header + 92 + channel * 4);
    if (flags & FORMAT_LUMINANCE)
        layout->masks[1] = layout->masks[2] = layout->masks[0];
    if (flags & FORMAT_ALPHA)
        layout->masks[0] = layout->masks[1] = layout->masks[2] = 0;
    if (!(flags & (FORMAT_ALPHA_PIXELS | FORMAT_ALPHA)))
        layout->masks[3] = 0;
    return (flags & (FORMAT_RGB | FORMAT_LUMINANCE | FORMAT_ALPHA)) &&
           (layout->bits == 8 || layout->bits == 16 || layout->bits == 24 || layout->bits == 32);
}

static size_t block_size(surface_kind kind) {
    return kind == KIND_BC1 || kind == KIND_BC4 ? 8 : 16;
}

// From the first length bytes of a file, at least its headers.
static bool layout_read(const unsigned char *bytes, size_t length, surface_layout *layout) {
    *layout = (surface_layout){};
    if (length < HEADER_SIZE || memcmp(bytes, "DDS ", 4) != 0 || little_endian(bytes + 4) != 124)
        return false;
    uint32_t height = little_endian(bytes + 12), width = little_endian(bytes + 16);
    if (width == 0 || height == 0 || width > SIDE_MAXIMUM || height > SIDE_MAXIMUM ||
        (uint64_t)width * height > PIXELS_MAXIMUM)
        return false;
    layout->width = (int)width, layout->height = (int)height;
    uint32_t code = little_endian(bytes + 84);
    bool     known;
    if (!(little_endian(bytes + 80) & FORMAT_FOUR_CHARACTER_CODE)) {
        layout->data_offset = HEADER_SIZE;
        known = masked_read(bytes, layout);
    } else if (code == CODE('D', 'X', '1', '0')) {
        layout->data_offset = DX10_HEADER_SIZE;
        known = length >= DX10_HEADER_SIZE && format_kind(little_endian(bytes + HEADER_SIZE), layout);
    } else {
        layout->data_offset = HEADER_SIZE;
        known = code_kind(code, layout);
    }
    if (!known)
        return false;
    if (layout->kind == KIND_MASKED)
        layout->data_size = ((size_t)width * layout->bits + 7) / 8 * height;
    else
        layout->data_size = (size_t)((width + 3) / 4) * ((height + 3) / 4) * block_size(layout->kind);
    return true;
}

static unsigned char unit_byte(float value) {
    value = value > 0 ? powf(value < 1 ? value : 1, 1 / 2.2f) : 0;  // linear light to the screen's
    return (unsigned char)lroundf(value * 255);
}

static void block_decode(surface_kind kind, const unsigned char *source, unsigned char rgba[16 * 4]) {
    unsigned char channels[16 * 2];
    float         color[16 * 3];
    switch (kind) {
    case KIND_BC1:
        bcdec_bc1(source, rgba, 16);
        break;
    case KIND_BC2:
        bcdec_bc2(source, rgba, 16);
        break;
    case KIND_BC3:
        bcdec_bc3(source, rgba, 16);
        break;
    case KIND_BC7:
        bcdec_bc7(source, rgba, 16);
        break;
    case KIND_BC4:
        bcdec_bc4(source, channels, 4);
        for (int pixel = 0; pixel < 16; pixel++)
            memcpy(&rgba[pixel * 4], (unsigned char[4]){channels[pixel], channels[pixel], channels[pixel], 255}, 4);
        break;
    case KIND_BC5:
        bcdec_bc5(source, channels, 8);
        for (int pixel = 0; pixel < 16; pixel++)
            memcpy(&rgba[pixel * 4], (unsigned char[4]){channels[pixel * 2], channels[pixel * 2 + 1], 0, 255}, 4);
        break;
    case KIND_BC6H_UNSIGNED:
    case KIND_BC6H_SIGNED:
        bcdec_bc6h_float(source, color, 12, kind == KIND_BC6H_SIGNED);
        for (int pixel = 0; pixel < 16; pixel++) {
            for (int channel = 0; channel < 3; channel++)
                rgba[pixel * 4 + channel] = unit_byte(color[pixel * 3 + channel]);
            rgba[pixel * 4 + 3] = 255;
        }
        break;
    case KIND_MASKED:
        unreachable();
    }
}

static void blocks_decode(const surface_layout *layout, const unsigned char *data, unsigned char *pixels) {
    unsigned char rgba[16 * 4];
    int           columns = (layout->width + 3) / 4, rows = (layout->height + 3) / 4;
    for (int row = 0; row < rows; row++)
        for (int column = 0; column < columns; column++) {
            block_decode(layout->kind, data + ((size_t)row * columns + column) * block_size(layout->kind), rgba);
            for (int line = 0; line < 4 && row * 4 + line < layout->height; line++) {
                int across = layout->width - column * 4 < 4 ? layout->width - column * 4 : 4;
                memcpy(&pixels[((size_t)(row * 4 + line) * layout->width + column * 4) * 4], &rgba[line * 16], across * 4);
            }
        }
}

static unsigned char channel_read(uint32_t value, uint32_t mask, unsigned char absent) {
    if (!mask)
        return absent;
    int      shift = __builtin_ctz(mask);
    uint64_t maximum = mask >> shift;
    return (unsigned char)(((value & mask) >> shift) * 255 / maximum);
}

static void masked_decode(const surface_layout *layout, const unsigned char *data, unsigned char *pixels) {
    size_t width = layout->width, stride = layout->bits / 8, pitch = (width * layout->bits + 7) / 8;
    for (size_t row = 0; row < (size_t)layout->height; row++)
        for (size_t column = 0; column < width; column++) {
            const unsigned char *at = data + row * pitch + column * stride;
            uint32_t             value = 0;
            for (size_t byte = 0; byte < stride; byte++)
                value |= (uint32_t)at[byte] << (byte * 8);
            unsigned char *pixel = &pixels[(row * width + column) * 4];
            for (int channel = 0; channel < 4; channel++)
                pixel[channel] = channel_read(value, layout->masks[channel], channel == 3 ? 255 : 0);
        }
}

// RGBA, freed with free.
static unsigned char *decode(const surface_layout *layout, const unsigned char *data, int *width, int *height) {
    unsigned char *pixels = malloc((size_t)layout->width * layout->height * 4);
    if (!pixels)
        return nullptr;
    if (layout->kind == KIND_MASKED)
        masked_decode(layout, data, pixels);
    else
        blocks_decode(layout, data, pixels);
    *width = layout->width, *height = layout->height;
    return pixels;
}

unsigned char *dds_from_memory(const unsigned char *bytes, size_t length, int *width, int *height) {
    surface_layout layout;
    if (!layout_read(bytes, length, &layout) || layout.data_offset > length ||
        layout.data_size > length - layout.data_offset)
        return nullptr;
    return decode(&layout, bytes + layout.data_offset, width, height);
}

// Only the headers are read, then only the first image's data.
static bool layout_load(FILE *file, surface_layout *layout) {
    unsigned char header[DX10_HEADER_SIZE];
    return layout_read(header, fread(header, 1, sizeof header, file), layout);
}

unsigned char *dds_load(const char *path, int *width, int *height) {
    FILE *file = fopen(path, "rbe");
    if (!file)
        return nullptr;
    surface_layout         layout;
    unsigned char *data = nullptr, *pixels = nullptr;
    if (layout_load(file, &layout) && fseek(file, (long)layout.data_offset, SEEK_SET) == 0 &&
        (data = malloc(layout.data_size)) && fread(data, 1, layout.data_size, file) == layout.data_size)
        pixels = decode(&layout, data, width, height);
    free(data);
    fclose(file);
    return pixels;
}

bool dds_info(const char *path, int *width, int *height) {
    FILE *file = fopen(path, "rbe");
    if (!file)
        return false;
    surface_layout layout;
    bool   known = layout_load(file, &layout);
    fclose(file);
    if (known)
        *width = layout.width, *height = layout.height;
    return known;
}
