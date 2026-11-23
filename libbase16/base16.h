// libbase16: a tinted-theming base16 scheme file read as 16 RGBA colors, base00 to base0F,
// the order sc2's host_palette takes.
#ifndef BASE16_H
#define BASE16_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Fills colors and returns true, or returns false and leaves colors as they were.
bool base16_read(const char *path, uint32_t colors[16]);

#ifdef __cplusplus
}
#endif

#endif
