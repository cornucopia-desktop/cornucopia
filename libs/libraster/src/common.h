// What libraster's files share; not part of the library's interface.
#ifndef RASTER_COMMON_H
#define RASTER_COMMON_H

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
// key's value in a `key:value` file of the mime database, or false.
bool  mime_pair(const char *file_name, const char *key, char *value, size_t capacity);
// A regular file's thumbnail from the shared cache, else made and stored for an image file.
struct stat;
bool  thumbnail_of(const char *path, const struct stat *status, int32_t size, raster_image *image);

#endif
