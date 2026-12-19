// What libraster's files share; not part of the library's interface.
#ifndef RASTER_COMMON_H
#define RASTER_COMMON_H

#include <pthread.h>
#include <stddef.h>

#include "raster.h"

enum { PATH_CAPACITY = 4096, DIRECTORIES_MAXIMUM = 16, GLOB_CAPACITY = 512 };  // a mime database line

// $XDG_DATA_HOME, then each of $XDG_DATA_DIRS; returns how many.
int  data_directories(char directories[DIRECTORIES_MAXIMUM][PATH_CAPACITY]);
// A DDS file's first image, RGBA, freed with free; nullptr when it is none dds.c reads.
unsigned char *dds_load(const char *path, int *width, int *height);
unsigned char *dds_from_memory(const unsigned char *bytes, size_t length, int *width, int *height);
// Its size, from its headers alone.
bool           dds_info(const char *path, int *width, int *height);
// An svg by its extension, else any image stb_image or dds.c reads, fit inside size by size.
bool image_load(const char *path, int32_t size, raster_image *image);
bool image_from_memory(const unsigned char *bytes, size_t length, int32_t size, raster_image *image);
// width by height scaled to fit inside size by size; the scale it took.
float image_fit(float width, float height, int32_t size, int *fitted_width, int *fitted_height);
// RGBA bytes scaled into width by height, each pixel the average of those it covers.
void  image_scale(const unsigned char *source, int source_width, int source_height, unsigned char *target, int width,
                  int height);
// Takes pixels, RGBA freed with free, and fits them into image at size; nullptr pixels give false.
bool  pixels_fit(unsigned char *pixels, int source_width, int source_height, int32_t size, raster_image *image);
// An svg rasterizer for this thread until it is put back; nullptr when memory is short.
struct NSVGrasterizer;
struct NSVGrasterizer *rasterizer_take(void);
void                   rasterizer_put(struct NSVGrasterizer *rasterizer);
// The mime database's icon for a type, and its generic one; nullptr when it names none.
const char *type_icon(const char *type);
const char *type_generic_icon(const char *type);
// items with room for one more after count, moved when it grew; nullptr when memory is short, items kept.
void *items_room(void *items, int *capacity, int count, size_t item_size);
// A regular file's thumbnail from the shared cache, else made and stored for an image file; a 3D
// model's is made by raster_thumbnail alone (thumbnail_model.c), so a program that never asks for
// one never links raster-models.
struct stat;
bool    thumbnail_of(const char *path, const struct stat *status, int32_t size, raster_image *image);
// The shared cache's side for a thumbnail asked at size: its folder's, at or above size.
int32_t thumbnail_made_size(int32_t size);
// made, path's thumbnail, stored in the shared cache and fit into image at size; made's pixels are taken.
bool    thumbnail_store(const char *path, const struct stat *status, int32_t size, raster_image *made,
                        raster_image *image);

// A model's triangles as a reader adds them, held inside the caps.
enum { MODEL_BYTES_MAXIMUM = 256 << 20, MODEL_TRIANGLES_MAXIMUM = 4000000, MODEL_VERTICES_MAXIMUM = 12000000 };
typedef struct {
    float    *positions;  // x, y, z of each vertex
    uint32_t *corners;    // a triangle's three vertex indexes
    int64_t   vertex_count, vertex_capacity, triangle_count, triangle_capacity;
} Mesh;
// False for a coordinate that is not finite or past 1e9, or past the caps; the reader then refuses.
bool mesh_vertex(Mesh *mesh, double x, double y, double z);
// False for an index that names no vertex, or past the caps.
bool mesh_triangle(Mesh *mesh, int64_t first, int64_t second, int64_t third);
void mesh_free(Mesh *mesh);

// A mesh with a unit normal a triangle, by its winding: what a view draws.
typedef struct {
    Mesh   mesh;
    float *normals;  // x, y, z of each triangle's
} Shape;
// What drawing a model works in, kept between frames and grown only when a frame needs more.
typedef struct {
    float *items;
    size_t capacity;
} Floats;
typedef struct {
    Floats depths;     // one a sample
    Floats projected;  // each vertex of the shape drawn: x, y in samples, depth toward the viewer
} Scratch;
void scratch_free(Scratch *scratch);
enum { MOVING_TRIANGLES_MAXIMUM = 100000 };  // flea's: a moving frame near one 120 Hz frame on a CPU
struct raster_model {
    Shape        whole;
    Shape        cut;     // whole clustered down to MOVING_TRIANGLES_MAXIMUM; made only when whole is past it
    const Shape *moving;  // what a moving view draws: cut, or whole when whole is under the maximum
    float        center[3], radius;  // the bounding box's center and half its diagonal
    pthread_mutex_t moving_mutex;  // held while a moving view draws in moving_scratch
    Scratch         moving_scratch;
};
// whole's normals, the center and radius, and cut when whole needs one; false when memory is short.
bool model_shapes_make(raster_model *model);
void shape_free(Shape *shape);

#endif
