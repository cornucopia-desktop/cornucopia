#include <stdlib.h>

#include "common.h"

struct raster_model {
    int64_t triangle_count;
};

struct raster_still {
    const raster_model *model;
    raster_view         view;
    uint32_t            ink;
    int32_t             width, height;
};

// (hole raster-model-read :tags (raster pre-release) :sev gap) reads no format yet: STL, OBJ, PLY, 3MF, AMF, G-code, then glTF/glb; caps after flea's limits.rs.
raster_model *raster_model_open(const char *path) {
    (void)path;
    return nullptr;
}

void raster_model_close(raster_model *model) {
    free(model);
}

// (hole raster-model-draw :tags (raster pre-release) :sev gap :needs raster-model-read) no rasterizer: home, the moving frame and the still draw nothing; port flea's raster.rs and camera.rs.
raster_view raster_model_home(const raster_model *model, int32_t width, int32_t height) {
    (void)model;
    return (raster_view){.scale = 1, .center_x = width / 2.0f, .center_y = height / 2.0f};
}

static bool side_fits(int32_t side) {
    return side >= 1 && side <= RASTER_MODEL_SIDE_MAXIMUM;
}

bool raster_model_draw_moving(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                              int32_t height, uint32_t *pixels) {
    (void)model, (void)view, (void)ink, (void)width, (void)height, (void)pixels;
    return false;
}

raster_still *raster_still_begin(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                                 int32_t height) {
    if (!model || !side_fits(width) || !side_fits(height))
        return nullptr;
    raster_still *still = malloc(sizeof *still);
    if (still)
        *still = (raster_still){model, view, ink, width, height};
    return still;
}

bool raster_still_step(raster_still *still, int64_t triangle_count) {
    (void)still, (void)triangle_count;
    return true;
}

bool raster_still_resolve(const raster_still *still, uint32_t *pixels) {
    (void)still, (void)pixels;
    return false;
}

void raster_still_end(raster_still *still) {
    free(still);
}
