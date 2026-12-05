#include <stdint.h>
#include <string.h>

#include "common.h"

// Binary: 80 header bytes, a triangle count, then 50 bytes a triangle (normal, three corners, an
// attribute word), little endian. Text: solid, then facets of three vertices, then endsolid.

enum { HEADER_SIZE = 84, FACET_SIZE = 50 };

static float float_at(const unsigned char *at) {
    uint32_t bits = (uint32_t)at[0] | (uint32_t)at[1] << 8 | (uint32_t)at[2] << 16 | (uint32_t)at[3] << 24;
    float    value;
    memcpy(&value, &bits, sizeof value);
    return value;
}

static bool binary_read(const unsigned char *bytes, uint32_t count, Mesh *mesh) {
    if (count > MODEL_TRIANGLES_MAXIMUM)
        return false;
    for (uint32_t facet = 0; facet < count; facet++) {
        const unsigned char *corners = bytes + HEADER_SIZE + (size_t)facet * FACET_SIZE + 12;
        int64_t              first = mesh->vertex_count;
        for (int corner = 0; corner < 3; corner++) {
            const unsigned char *at = corners + corner * 12;
            if (!mesh_vertex(mesh, float_at(at), float_at(at + 4), float_at(at + 8)))
                return false;
        }
        if (!mesh_triangle(mesh, first, first + 1, first + 2))
            return false;
    }
    return true;
}

static void space_skip(const char **at) {
    while (**at == ' ' || **at == '\t' || **at == '\r' || **at == '\n')
        (*at)++;
}

// The next word is keyword, which is passed.
static bool keyword(const char **at, const char *word) {
    space_skip(at);
    size_t length = strlen(word);
    if (strncmp(*at, word, length) != 0)
        return false;
    char after = (*at)[length];
    if (after && after != ' ' && after != '\t' && after != '\r' && after != '\n')
        return false;
    *at += length;
    return true;
}

static void line_skip(const char **at) {
    *at += strcspn(*at, "\n");
}

static bool facet_read(const char **at, Mesh *mesh) {
    double normal[3];
    if (!keyword(at, "normal") || !number_read(at, &normal[0]) || !number_read(at, &normal[1]) ||
        !number_read(at, &normal[2]) || !keyword(at, "outer") || !keyword(at, "loop"))
        return false;
    int64_t first = mesh->vertex_count;
    for (int corner = 0; corner < 3; corner++) {
        double x, y, z;
        if (!keyword(at, "vertex") || !number_read(at, &x) || !number_read(at, &y) || !number_read(at, &z) ||
            !mesh_vertex(mesh, x, y, z))
            return false;
    }
    return keyword(at, "endloop") && keyword(at, "endfacet") && mesh_triangle(mesh, first, first + 1, first + 2);
}

// Every solid in the file, each closed by endsolid.
static bool text_read(const char *at, Mesh *mesh) {
    space_skip(&at);
    while (*at) {
        if (!keyword(&at, "solid"))
            return false;
        line_skip(&at);
        while (!keyword(&at, "endsolid"))
            if (!keyword(&at, "facet") || !facet_read(&at, mesh))
                return false;
        line_skip(&at);
        space_skip(&at);
    }
    return true;
}

bool stl_read(const unsigned char *bytes, size_t length, Mesh *mesh) {
    if (length >= HEADER_SIZE) {
        uint32_t count = (uint32_t)bytes[80] | (uint32_t)bytes[81] << 8 | (uint32_t)bytes[82] << 16 |
                         (uint32_t)bytes[83] << 24;
        if (HEADER_SIZE + (uint64_t)count * FACET_SIZE == length)
            return binary_read(bytes, count, mesh);
    }
    return memchr(bytes, 0, length) == nullptr && text_read((const char *)bytes, mesh);
}
