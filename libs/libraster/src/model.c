#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include "common.h"

static const double COORDINATE_MAXIMUM = 1e9;  // flea's; past it a file is refused, not clipped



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


// polysmelt's, in ../models: its own staticlib, or inside a program's (pearuser's rust-util-deps).
typedef struct {
    float    *positions;  // x, y, z of each vertex
    size_t    vertex_count;
    uint32_t *corners;  // three vertex indexes a triangle
    size_t    triangle_count;
} ModelsMesh;
bool raster_models_read(const unsigned char *bytes, size_t length, const char *name, ModelsMesh *mesh);
void raster_models_free(ModelsMesh *mesh);

// (hole raster-model-gcode :tags (raster pre-release) :sev gap) no G-code: polysmelt reads none; flea's gcode.rs (MIT) draws a toolpath as lines.
static const char *const extensions[] = {".stl", ".obj", ".ply", ".3mf", ".amf", ".gltf", ".glb"};

bool raster_model_named(const char *name) {
    const char *extension = name ? strrchr(name, '.') : nullptr;
    for (size_t index = 0; extension && index < sizeof extensions / sizeof extensions[0]; index++)
        if (strcasecmp(extension, extensions[index]) == 0)
            return true;
    return false;
}

// Each vertex and triangle polysmelt read, held to the caps. False for none of either.
static bool mesh_take(Mesh *mesh, const ModelsMesh *read) {
    if (!read->vertex_count || read->vertex_count > MODEL_VERTICES_MAXIMUM || !read->triangle_count ||
        read->triangle_count > MODEL_TRIANGLES_MAXIMUM)
        return false;
    mesh->positions = malloc(read->vertex_count * 3 * sizeof *mesh->positions);
    mesh->corners = malloc(read->triangle_count * 3 * sizeof *mesh->corners);
    if (!mesh->positions || !mesh->corners)
        return false;
    mesh->vertex_capacity = (int64_t)read->vertex_count;
    mesh->triangle_capacity = (int64_t)read->triangle_count;
    for (size_t vertex = 0; vertex < read->vertex_count; vertex++) {
        const float *position = read->positions + vertex * 3;
        if (!mesh_vertex(mesh, position[0], position[1], position[2]))
            return false;
    }
    for (size_t triangle = 0; triangle < read->triangle_count; triangle++) {
        const uint32_t *corners = read->corners + triangle * 3;
        if (!mesh_triangle(mesh, corners[0], corners[1], corners[2]))
            return false;
    }
    return true;
}

raster_model *raster_model_open(const char *path) {
    if (!path || !raster_model_named(path))
        return nullptr;
    size_t         length;
    unsigned char *bytes = file_read(path, MODEL_BYTES_MAXIMUM, &length);
    if (!bytes)
        return nullptr;
    const char   *name = strrchr(path, '/') ? strrchr(path, '/') + 1 : path;
    ModelsMesh    read = {0};
    bool          parsed = raster_models_read(bytes, length, name, &read);
    free(bytes);  // read owns its arrays
    raster_model *model = parsed ? calloc(1, sizeof *model) : nullptr;
    if (model)
        pthread_mutex_init(&model->moving_mutex, nullptr);
    bool taken = model && mesh_take(&model->whole.mesh, &read);
    if (parsed)
        raster_models_free(&read);
    if (!taken || !model_shapes_make(model)) {
        raster_model_close(model);
        return nullptr;
    }
    return model;
}

int64_t raster_model_triangle_count(const raster_model *model) {
    return model ? model->whole.mesh.triangle_count : 0;
}

void raster_model_close(raster_model *model) {
    if (!model)
        return;
    shape_free(&model->whole);
    shape_free(&model->cut);
    scratch_free(&model->moving_scratch);
    pthread_mutex_destroy(&model->moving_mutex);
    free(model);
}
