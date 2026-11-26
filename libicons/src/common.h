// What libicons' files share; not part of the library's interface.
#ifndef ICONS_COMMON_H
#define ICONS_COMMON_H

#include <stddef.h>

#include "icons.h"

enum { PATH_CAPACITY = 4096, DIRECTORIES_MAXIMUM = 16 };

// $XDG_DATA_HOME, then each of $XDG_DATA_DIRS; returns how many.
int  data_directories(char directories[DIRECTORIES_MAXIMUM][PATH_CAPACITY]);
// An svg by its extension, else any image stb_image reads, fit inside size by size.
bool image_load(const char *path, int32_t size, icons_image *image);
bool image_from_memory(const unsigned char *bytes, size_t length, int32_t size, icons_image *image);

#endif
