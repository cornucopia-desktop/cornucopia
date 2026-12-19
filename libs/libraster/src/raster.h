// libraster: pixels from files as RGBA: freedesktop icons, images, thumbnails and the drag stack (decision 13 in ../ws.md).
#ifndef RASTER_H
#define RASTER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t   width, height;  // fit inside the size asked for, the image's shape kept
    uint32_t *pixels;         // R, G, B, A bytes, unpremultiplied, as sc2's pixels; raster_free releases it
} raster_image;

// The theme and the lookups by name, app, path and type share caches: one thread at a time.
// raster_thumbnail, raster_type_of_name, raster_image_by_file and raster_image_by_memory take any thread.

// The icon theme the lookups take first, then the ones it inherits, then hicolor. 0 or "" for
// hicolor alone, which is also where it starts.
void raster_icon_theme(const char *name);
// Each fills image and returns true, or returns false when nothing is found.
bool raster_icon_by_name(const char *name, int32_t size, raster_image *image);
bool raster_icon_by_app(const char *app_id, int32_t size, raster_image *image);
// Its thumbnail, else its type's icon. A 3D model's thumbnail only once the shared cache holds one,
// so this never reads a model, nor links raster-models.
bool raster_icon_by_path(const char *path, int32_t size, raster_image *image);
// A regular file's thumbnail from the shared cache, else made and stored for an image file, or a
// 3D model under 100 MB: its home view, light gray on clear, which suits any theme.
bool raster_thumbnail(const char *path, int32_t size, raster_image *image);
// A mime type's icon, as "inode/directory" or what raster_type_of_name gives.
bool raster_icon_by_type(const char *type, int32_t size, raster_image *image);
// shared-mime-info's type for a file name, by its globs alone; application/octet-stream when none
// match. Lives as long as the program.
const char *raster_type_of_name(const char *name);
// name in an application's own icon folder alone; the theme is the caller's to try after.
bool raster_icon_by_name_in(const char *folder, const char *name, int32_t size, raster_image *image);
// The image file at its own size: any image stb_image reads, no svg.
bool raster_image_by_file(const char *path, raster_image *image);
bool raster_image_by_memory(const unsigned char *bytes, size_t length, raster_image *image);  // an image file's bytes
// What a drag of count files shows, inside size by size: the first RASTER_STACK_SHOWN images, each
// a step down and right of the one before, the first on top, and count in a badge at the corner
// when it is more than one. badge and ink are RGBA. False when there is no image, one has no
// pixels, count is less than image_count, or size is outside RASTER_STACK_SIZE_MINIMUM to _MAXIMUM.
enum { RASTER_STACK_SHOWN = 3, RASTER_STACK_SIZE_MINIMUM = 16, RASTER_STACK_SIZE_MAXIMUM = 1024 };
bool raster_stack(const raster_image *images, int32_t image_count, int64_t count, uint32_t badge, uint32_t ink,
                  int32_t size, raster_image *stack);
void raster_free(raster_image *image);

// A 3D model's triangles, whole and cut down for a moving view. Any thread may draw it; moving
// frames of one model wait for each other, as they share its buffers.
typedef struct raster_model raster_model;
// Where a model is seen from: turned by azimuth and elevation (radians), scale pixels to a model
// unit, the model's center at center_x, center_y pixels. Orthographic.
typedef struct {
    float azimuth, elevation, scale, center_x, center_y;
} raster_view;
// A settled view's drawing of the whole mesh at 2×2 samples, done a few triangles at a time.
typedef struct raster_still raster_still;

// The model in a 3D file, by its extension: .stl, .obj, .ply, .3mf, .amf, .gltf or .glb, read by
// polysmelt (../models, a Rust staticlib a C program links beside this). nullptr when it
// is none of those, no regular file, holds no triangle, or is past the caps: 256 MiB, 4M triangles,
// 12M vertices, coordinates finite and within 1e9.
raster_model *raster_model_open(const char *path);
// Whether name's extension is one raster_model_open reads.
bool          raster_model_named(const char *name);
void          raster_model_close(raster_model *model);
// How many triangles it holds; a model has at least one, so 0 is only for no model.
int64_t       raster_model_triangle_count(const raster_model *model);
// Isometric, the whole model inside width by height.
raster_view   raster_model_home(const raster_model *model, int32_t width, int32_t height);
// A moving view's frame: the cut-down mesh at one sample a pixel, in ink's shades on a clear ground,
// into pixels, width × height RGBA. False for no model or pixels, or a size outside 1 to
// RASTER_MODEL_SIDE_MAXIMUM.
enum { RASTER_MODEL_SIDE_MAXIMUM = 4096 };
bool          raster_model_draw_moving(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                                       int32_t height, uint32_t *pixels);
// Holds the model, which must outlive it; nullptr when the size is refused or memory is short.
raster_still *raster_still_begin(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                                 int32_t height);
// Draws up to triangle_count more; true once every triangle is drawn.
bool          raster_still_step(raster_still *still, int64_t triangle_count);
// What is drawn so far, into pixels at the still's width × height.
bool          raster_still_resolve(const raster_still *still, uint32_t *pixels);
void          raster_still_end(raster_still *still);

#ifdef __cplusplus
}
#endif

#endif
