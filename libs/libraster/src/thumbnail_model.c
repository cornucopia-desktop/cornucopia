#include <stdlib.h>
#include <sys/stat.h>

#include "common.h"

enum { MODEL_THUMBNAIL_BYTES_MAXIMUM = 100 * 1000 * 1000 };  // past it, a model gets no thumbnail
static const uint32_t MODEL_THUMBNAIL_INK = 0xffc8c8c8;      // light gray, as R, G, B, A bytes

// Its home view, square at the cache's size.
static bool model_thumbnail_make(const char *path, const struct stat *status, int32_t size, raster_image *image) {
    raster_model *model = raster_model_open(path);
    if (!model)
        return false;
    int32_t       side = thumbnail_made_size(size);
    raster_image  made = {side, side, malloc((size_t)side * side * sizeof(uint32_t))};
    raster_still *still = made.pixels ? raster_still_begin(model, raster_model_home(model, side, side),
                                                           MODEL_THUMBNAIL_INK, side, side)
                                      : nullptr;
    bool drawn = still != nullptr;
    while (drawn && !raster_still_step(still, INT64_MAX)) {}
    drawn = drawn && raster_still_resolve(still, made.pixels);
    raster_still_end(still);
    raster_model_close(model);
    if (!drawn) {
        raster_free(&made);
        return false;
    }
    return thumbnail_store(path, status, size, &made, image);
}

bool raster_thumbnail(const char *path, int32_t size, raster_image *image) {
    struct stat status;
    if (stat(path, &status) != 0)
        return false;
    return thumbnail_of(path, &status, size, image) ||
           (size > 0 && S_ISREG(status.st_mode) && status.st_size <= MODEL_THUMBNAIL_BYTES_MAXIMUM &&
            raster_model_named(path) && model_thumbnail_make(path, &status, size, image));
}
