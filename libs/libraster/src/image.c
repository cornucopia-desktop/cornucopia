#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"
#define NANOSVG_IMPLEMENTATION
#include "nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "nanosvgrast.h"

#include "common.h"
#include "forms.h"

int data_directories(char directories[DIRECTORIES_MAXIMUM][PATH_CAPACITY]) {
    const char *data = getenv("XDG_DATA_DIRS");
    int         count = 0;
    if (forms_path("~/.local/share/", directories[count], PATH_CAPACITY)) {
        directories[count][strlen(directories[count]) - 1] = 0;  // the / forms_path needs after the folder
        count++;
    }
    data = data && data[0] ? data : "/usr/local/share:/usr/share";
    while (*data && count < DIRECTORIES_MAXIMUM) {
        size_t length = strcspn(data, ":");
        if (length && length < PATH_CAPACITY)
            snprintf(directories[count++], PATH_CAPACITY, "%.*s", (int)length, data);
        data += length + (data[length] == ':');
    }
    return count;
}

// width by height scaled to fit inside size by size; the scale it took.
float image_fit(float width, float height, int32_t size, int *fitted_width, int *fitted_height) {
    float scale = size / fmaxf(width, height);
    *fitted_width = (int)fmaxf(1, lroundf(width * scale));
    *fitted_height = (int)fmaxf(1, lroundf(height * scale));
    return scale;
}

// Each pixel the average of the source pixels it covers, colors weighted by alpha so clear
// pixels leave no dark edge. RGBA bytes.
void image_scale(const unsigned char *source, int source_width, int source_height, unsigned char *target, int width,
                  int height) {
    for (int row = 0; row < height; row++) {
        int top = row * source_height / height, bottom = (row + 1) * source_height / height;
        bottom = bottom > top ? bottom : top + 1;
        for (int column = 0; column < width; column++) {
            int left = column * source_width / width, right = (column + 1) * source_width / width;
            right = right > left ? right : left + 1;
            uint64_t sums[4] = {0};
            for (int source_row = top; source_row < bottom; source_row++)
                for (int source_column = left; source_column < right; source_column++) {
                    const unsigned char *pixel = &source[(source_row * source_width + source_column) * 4];
                    for (int channel = 0; channel < 3; channel++)
                        sums[channel] += pixel[channel] * pixel[3];
                    sums[3] += pixel[3];
                }
            unsigned char *pixel = &target[(row * width + column) * 4];
            uint64_t       count = (uint64_t)(bottom - top) * (right - left);
            for (int channel = 0; channel < 3; channel++)
                pixel[channel] = sums[3] ? (unsigned char)(sums[channel] / sums[3]) : 0;
            pixel[3] = (unsigned char)(sums[3] / count);
        }
    }
}

// stb_image's formats, else a DDS file. RGBA, freed with free, as stbi_image_free does.
static unsigned char *pixels_load(const char *path, int *width, int *height) {
    int            channels;
    unsigned char *pixels = stbi_load(path, width, height, &channels, 4);
    return pixels ? pixels : dds_load(path, width, height);
}

static unsigned char *pixels_from_memory(const unsigned char *bytes, size_t length, int *width, int *height) {
    int            channels;
    unsigned char *pixels = stbi_load_from_memory(bytes, (int)length, width, height, &channels, 4);
    return pixels ? pixels : dds_from_memory(bytes, length, width, height);
}

bool pixels_fit(unsigned char *pixels, int source_width, int source_height, int32_t size, raster_image *image) {
    if (!pixels)
        return false;
    int width, height;
    image_fit(source_width, source_height, size, &width, &height);
    if (width == source_width && height == source_height) {
        *image = (raster_image){width, height, (uint32_t *)pixels};
        return true;
    }
    uint32_t *fitted = malloc((size_t)width * height * 4);
    if (fitted)
        image_scale(pixels, source_width, source_height, (unsigned char *)fitted, width, height);
    free(pixels);
    if (!fitted)
        return false;
    *image = (raster_image){width, height, fitted};
    return true;
}

static _Atomic(NSVGrasterizer *) spare_rasterizer;  // kept for the next svg, as its buffers are grown

NSVGrasterizer *rasterizer_take(void) {
    NSVGrasterizer *spare = atomic_exchange(&spare_rasterizer, nullptr);
    return spare ? spare : nsvgCreateRasterizer();
}

void rasterizer_put(NSVGrasterizer *rasterizer) {
    nsvgDeleteRasterizer(atomic_exchange(&spare_rasterizer, rasterizer));
}

static bool svg_load(const char *path, int32_t size, raster_image *image) {
    NSVGimage *svg = nsvgParseFromFile(path, "px", 96);
    if (!svg)
        return false;
    bool ok = false;
    if (svg->width > 0 && svg->height > 0) {
        int             width, height;
        float           factor = image_fit(svg->width, svg->height, size, &width, &height);
        NSVGrasterizer *rasterizer = rasterizer_take();
        uint32_t       *pixels = calloc((size_t)width * height, 4);
        if (rasterizer && pixels) {
            nsvgRasterize(rasterizer, svg, 0, 0, factor, (unsigned char *)pixels, width, height, width * 4);
            *image = (raster_image){width, height, pixels};
            pixels = nullptr;
            ok = true;
        }
        free(pixels);
        rasterizer_put(rasterizer);
    }
    nsvgDelete(svg);
    return ok;
}

bool image_load(const char *path, int32_t size, raster_image *image) {
    if (size <= 0)
        return false;
    const char *extension = strrchr(path, '.');
    if (extension && strcasecmp(extension, ".svg") == 0)
        return svg_load(path, size, image);
    int            width, height;
    unsigned char *pixels = pixels_load(path, &width, &height);  // before width and height are read
    return pixels_fit(pixels, width, height, size, image);
}

bool image_from_memory(const unsigned char *bytes, size_t length, int32_t size, raster_image *image) {
    if (size <= 0)
        return false;
    int            width, height;
    unsigned char *pixels = pixels_from_memory(bytes, length, &width, &height);
    return pixels_fit(pixels, width, height, size, image);
}

static bool own_size(unsigned char *pixels, int width, int height, raster_image *image) {
    if (!pixels)
        return false;
    *image = (raster_image){width, height, (uint32_t *)pixels};  // freed with free, as raster_free does
    return true;
}

bool raster_image_by_file(const char *path, raster_image *image) {
    int            width, height;
    unsigned char *pixels = pixels_load(path, &width, &height);  // before width and height are read
    return own_size(pixels, width, height, image);
}

bool raster_image_by_memory(const unsigned char *bytes, size_t length, raster_image *image) {
    int            width, height;
    unsigned char *pixels = pixels_from_memory(bytes, length, &width, &height);
    return own_size(pixels, width, height, image);
}

void raster_free(raster_image *image) {
    free(image->pixels);
    image->pixels = nullptr;
}
