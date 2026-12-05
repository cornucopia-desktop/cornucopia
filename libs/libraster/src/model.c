#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include "common.h"

static const double COORDINATE_MAXIMUM = 1e9;  // flea's; past it a file is refused, not clipped

struct raster_model {
    Mesh  mesh;
    float minimum[3], maximum[3];  // the bounds of every vertex
};

struct raster_still {
    const raster_model *model;
    raster_view         view;
    uint32_t            ink;
    int32_t             width, height;
};

// A regular file's bytes and a 0 after them, freed with free; nullptr for anything else, or one past
// maximum bytes. Opened without waiting, so a pipe named as a model is never read.
static unsigned char *file_read(const char *path, size_t maximum, size_t *length) {
    int descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (descriptor < 0)
        return nullptr;
    struct stat    status;
    unsigned char *bytes = nullptr;
    if (fstat(descriptor, &status) == 0 && S_ISREG(status.st_mode) && (uint64_t)status.st_size <= maximum &&
        (bytes = malloc((size_t)status.st_size + 1))) {
        size_t size = (size_t)status.st_size, done = 0;
        while (done < size) {
            ssize_t count = read(descriptor, bytes + done, size - done);
            if (count > 0)
                done += (size_t)count;
            else if (count == 0 || errno != EINTR)
                break;
        }
        if (done == size) {
            bytes[size] = 0;
            *length = size;
        } else {
            free(bytes);
            bytes = nullptr;
        }
    }
    close(descriptor);
    return bytes;
}

static bool grow(void **items, int64_t *capacity, int64_t count, int64_t maximum, size_t item_size) {
    if (count < *capacity)
        return true;
    if (count >= maximum)
        return false;
    int64_t larger = *capacity ? *capacity * 2 : 1024;
    larger = larger < maximum ? larger : maximum;
    void *grown = realloc(*items, (size_t)larger * item_size);
    if (!grown)
        return false;
    *items = grown, *capacity = larger;
    return true;
}

bool mesh_vertex(Mesh *mesh, double x, double y, double z) {
    double coordinates[3] = {x, y, z};
    for (int axis = 0; axis < 3; axis++)
        if (!isfinite(coordinates[axis]) || fabs(coordinates[axis]) > COORDINATE_MAXIMUM)
            return false;
    if (!grow((void **)&mesh->positions, &mesh->vertex_capacity, mesh->vertex_count, MODEL_VERTICES_MAXIMUM,
              3 * sizeof *mesh->positions))
        return false;
    float *position = mesh->positions + mesh->vertex_count++ * 3;
    position[0] = (float)x, position[1] = (float)y, position[2] = (float)z;
    return true;
}

bool mesh_triangle(Mesh *mesh, int64_t first, int64_t second, int64_t third) {
    int64_t corners[3] = {first, second, third};
    for (int corner = 0; corner < 3; corner++)
        if (corners[corner] < 0 || corners[corner] >= mesh->vertex_count)
            return false;
    if (!grow((void **)&mesh->corners, &mesh->triangle_capacity, mesh->triangle_count, MODEL_TRIANGLES_MAXIMUM,
              3 * sizeof *mesh->corners))
        return false;
    uint32_t *triangle = mesh->corners + mesh->triangle_count++ * 3;
    triangle[0] = (uint32_t)first, triangle[1] = (uint32_t)second, triangle[2] = (uint32_t)third;
    return true;
}

void mesh_free(Mesh *mesh) {
    free(mesh->positions);
    free(mesh->corners);
    *mesh = (Mesh){0};
}

static locale_t       c_locale;
static pthread_once_t c_locale_once = PTHREAD_ONCE_INIT;

static void c_locale_make(void) {
    c_locale = newlocale(LC_NUMERIC_MASK, "C", (locale_t)0);
}

bool number_read(const char **at, double *value) {
    pthread_once(&c_locale_once, c_locale_make);
    if (!c_locale)
        return false;
    char *end;
    *value = strtod_l(*at, &end, c_locale);
    if (end == *at || !isfinite(*value))
        return false;
    *at = end;
    return true;
}

static void bounds_find(raster_model *model) {
    const Mesh *mesh = &model->mesh;
    for (int axis = 0; axis < 3; axis++)
        model->minimum[axis] = model->maximum[axis] = mesh->positions[axis];
    for (int64_t vertex = 1; vertex < mesh->vertex_count; vertex++)
        for (int axis = 0; axis < 3; axis++) {
            float value = mesh->positions[vertex * 3 + axis];
            model->minimum[axis] = fminf(model->minimum[axis], value);
            model->maximum[axis] = fmaxf(model->maximum[axis], value);
        }
}

// (hole raster-model-formats :tags (raster pre-release) :sev gap) STL alone is read; OBJ, PLY, 3MF, AMF and G-code to come, then glTF/glb.
raster_model *raster_model_open(const char *path) {
    const char *extension = path ? strrchr(path, '.') : nullptr;
    if (!extension || strcasecmp(extension, ".stl") != 0)
        return nullptr;
    size_t         length;
    unsigned char *bytes = file_read(path, MODEL_BYTES_MAXIMUM, &length);
    if (!bytes)
        return nullptr;
    raster_model *model = calloc(1, sizeof *model);
    bool          read = model && stl_read(bytes, length, &model->mesh) && model->mesh.triangle_count > 0;
    free(bytes);
    if (!read) {
        raster_model_close(model);
        return nullptr;
    }
    bounds_find(model);
    return model;
}

int64_t raster_model_triangle_count(const raster_model *model) {
    return model ? model->mesh.triangle_count : 0;
}

void raster_model_close(raster_model *model) {
    if (!model)
        return;
    mesh_free(&model->mesh);
    free(model);
}

// (hole raster-model-draw :tags (raster pre-release) :sev gap) no rasterizer: home, the moving frame and the still draw nothing; port flea's raster.rs and camera.rs.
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
