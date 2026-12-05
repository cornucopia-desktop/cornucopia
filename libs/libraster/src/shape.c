// The cut is flea's decimate (github.com/thisisgm/flea, ui_logic_model_preview/scene.rs), Copyright (c)
// 2026 GM, under the MIT License in ../LICENSE-flea: vertices clustered on a grid, coarser until few enough remain.

#include <math.h>
#include <stdlib.h>

#include "common.h"

typedef struct {
    uint64_t key;     // the cell's x, y, z, 21 bits each, plus 1 so 0 is a free slot
    uint32_t vertex;  // the cell's first vertex in the cut
} Cell;

typedef struct {
    Cell  *cells;
    size_t capacity, count;  // capacity a power of two
} Cells;

static uint64_t mixed(uint64_t key) {  // splitmix64's finalizer
    key = (key ^ (key >> 30)) * 0xbf58476d1ce4e5b9u;
    key = (key ^ (key >> 27)) * 0x94d049bb133111ebu;
    return key ^ (key >> 31);
}

static Cell *cell_find(Cells *cells, uint64_t key) {
    size_t at = mixed(key) & (cells->capacity - 1);
    while (cells->cells[at].key && cells->cells[at].key != key)
        at = (at + 1) & (cells->capacity - 1);
    return &cells->cells[at];
}

static bool cells_grow(Cells *cells) {
    if (cells->count * 2 < cells->capacity)
        return true;
    Cells larger = {calloc(cells->capacity * 2, sizeof(Cell)), cells->capacity * 2, cells->count};
    if (!larger.cells)
        return false;
    for (size_t at = 0; at < cells->capacity; at++)
        if (cells->cells[at].key)
            *cell_find(&larger, cells->cells[at].key) = cells->cells[at];
    free(cells->cells);
    *cells = larger;
    return true;
}

// The cut's vertex for position's cell, added when the cell is new; false when memory is short.
static bool cell_vertex(Cells *cells, Mesh *cut, const float minimum[3], float size, const float *position,
                        uint32_t *vertex) {
    uint64_t key = 1;
    for (int axis = 0; axis < 3; axis++)
        key += (uint64_t)fminf(fmaxf((position[axis] - minimum[axis]) / size, 0), (1 << 21) - 1) << (axis * 21);
    if (!cells_grow(cells))
        return false;
    Cell *cell = cell_find(cells, key);
    if (!cell->key) {
        if (!mesh_vertex(cut, position[0], position[1], position[2]))
            return false;
        *cell = (Cell){key, (uint32_t)(cut->vertex_count - 1)};
        cells->count++;
    }
    *vertex = cell->vertex;
    return true;
}

// whole's triangles over a grid of cells size wide; a triangle whose corners share a cell is dropped.
static bool cluster(const Mesh *whole, const float minimum[3], float size, Mesh *cut) {
    Cells cells = {calloc(1024, sizeof(Cell)), 1024, 0};
    bool  made = cells.cells != nullptr;
    for (int64_t triangle = 0; made && triangle < whole->triangle_count; triangle++) {
        uint32_t corners[3];
        for (int corner = 0; made && corner < 3; corner++)
            made = cell_vertex(&cells, cut, minimum, size, whole->positions + (size_t)whole->corners[triangle * 3 + corner] * 3,
                               &corners[corner]);
        if (made && corners[0] != corners[1] && corners[1] != corners[2] && corners[0] != corners[2])
            made = mesh_triangle(cut, corners[0], corners[1], corners[2]);
    }
    free(cells.cells);
    return made;
}

static bool normals_make(Shape *shape) {
    const Mesh *mesh = &shape->mesh;
    shape->normals = malloc((size_t)mesh->triangle_count * 3 * sizeof *shape->normals);
    if (!shape->normals)
        return false;
    for (int64_t triangle = 0; triangle < mesh->triangle_count; triangle++) {
        const float *corners[3];
        for (int corner = 0; corner < 3; corner++)
            corners[corner] = mesh->positions + (size_t)mesh->corners[triangle * 3 + corner] * 3;
        float along[3], across[3], *normal = shape->normals + triangle * 3;
        for (int axis = 0; axis < 3; axis++)
            along[axis] = corners[1][axis] - corners[0][axis], across[axis] = corners[2][axis] - corners[0][axis];
        normal[0] = along[1] * across[2] - along[2] * across[1];
        normal[1] = along[2] * across[0] - along[0] * across[2];
        normal[2] = along[0] * across[1] - along[1] * across[0];
        float length = sqrtf(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]);
        for (int axis = 0; length > 0 && axis < 3; axis++)
            normal[axis] /= length;
    }
    return true;
}

bool model_shapes_make(raster_model *model) {
    const Mesh *whole = &model->whole.mesh;
    float       minimum[3], maximum[3];
    for (int axis = 0; axis < 3; axis++)
        minimum[axis] = maximum[axis] = whole->positions[axis];
    for (int64_t vertex = 1; vertex < whole->vertex_count; vertex++)
        for (int axis = 0; axis < 3; axis++) {
            minimum[axis] = fminf(minimum[axis], whole->positions[vertex * 3 + axis]);
            maximum[axis] = fmaxf(maximum[axis], whole->positions[vertex * 3 + axis]);
        }
    float diagonal = 0, span = 0;
    for (int axis = 0; axis < 3; axis++) {
        model->center[axis] = (minimum[axis] + maximum[axis]) / 2;
        diagonal += (maximum[axis] - minimum[axis]) * (maximum[axis] - minimum[axis]);
        span = fmaxf(span, maximum[axis] - minimum[axis]);
    }
    model->radius = sqrtf(diagonal) / 2;
    if (!normals_make(&model->whole))
        return false;
    model->moving = &model->whole;
    if (whole->triangle_count <= MOVING_TRIANGLES_MAXIMUM)
        return true;
    for (float cells = fmaxf(sqrtf(MOVING_TRIANGLES_MAXIMUM) * 1.5f, 2);; cells = fmaxf(floorf(cells * 0.7f), 2)) {
        shape_free(&model->cut);
        if (!cluster(whole, minimum, fmaxf(span, 1e-6f) / cells, &model->cut.mesh))
            return false;
        if (model->cut.mesh.triangle_count <= MOVING_TRIANGLES_MAXIMUM || cells <= 2)
            break;
    }
    if (model->cut.mesh.triangle_count == 0)
        return true;  // every triangle collapsed: the whole one moves
    if (!normals_make(&model->cut))
        return false;
    model->moving = &model->cut;
    return true;
}

void shape_free(Shape *shape) {
    mesh_free(&shape->mesh);
    free(shape->normals);
    shape->normals = nullptr;
}
