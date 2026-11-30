// libicons: freedesktop icons and thumbnails as RGBA at a requested pixel size (decision 13 in ../ws.md).
#ifndef ICONS_H
#define ICONS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t   width, height;  // fit inside the size asked for, the image's shape kept
    uint32_t *pixels;         // R, G, B, A bytes, unpremultiplied, as sc2's pixels; icons_free releases it
} icons_image;

// The theme and the lookups by name, app, path and type share caches: one thread at a time.
// icons_thumbnail, icons_type_of_name, icons_by_file and icons_by_memory take any thread.

// The icon theme the lookups take first, then the ones it inherits, then hicolor. 0 or "" for
// hicolor alone, which is also where it starts.
void icons_theme(const char *name);
// Each fills image and returns true, or returns false when nothing is found.
bool icons_by_name(const char *name, int32_t size, icons_image *image);
bool icons_by_app(const char *app_id, int32_t size, icons_image *image);
// Its thumbnail, else its type's icon.
bool icons_by_path(const char *path, int32_t size, icons_image *image);
// A regular file's thumbnail from the shared cache, else made and stored for an image file.
bool icons_thumbnail(const char *path, int32_t size, icons_image *image);
// A mime type's icon, as "inode/directory" or what icons_type_of_name gives.
bool icons_by_type(const char *type, int32_t size, icons_image *image);
// shared-mime-info's type for a file name, by its globs alone; application/octet-stream when none
// match. Lives as long as the program.
const char *icons_type_of_name(const char *name);
// name in an application's own icon folder alone; the theme is the caller's to try after.
bool icons_by_name_in(const char *folder, const char *name, int32_t size, icons_image *image);
// The image file at its own size: any image stb_image reads, no svg.
bool icons_by_file(const char *path, icons_image *image);
bool icons_by_memory(const unsigned char *bytes, size_t length, icons_image *image);  // an image file's bytes
void icons_free(icons_image *image);

#ifdef __cplusplus
}
#endif

#endif
