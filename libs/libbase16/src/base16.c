#include <ctype.h>
#include <stdio.h>
#include <string.h>

#include "base16.h"

// 0 to 15, or -1 when it is not a hex digit.
static int digit_value(char character) {
    const char *digits = "0123456789abcdef";
    const char *found = character ? strchr(digits, tolower((unsigned char)character)) : nullptr;
    return found ? (int)(found - digits) : -1;
}

// (hole base16-read-forms :tags (ui post-release-feature) :sev gap :needs base16-forms-schemes) reads tinted-theming YAML; it should read the forms scheme files, through libforms.
// Each color is a line `base0X: "#rrggbb"`, anywhere in the file; indent, quotes and # are optional.
static bool stream_read(FILE *stream, uint32_t colors[16]) {
    uint32_t found[16], seen = 0;
    char     line[512];
    while (fgets(line, sizeof line, stream)) {
        const char *at = line + strspn(line, " \t");
        int         index = strncmp(at, "base0", 5) == 0 && at[6] == ':' ? digit_value(at[5]) : -1;
        if (index < 0)
            continue;
        const char *value = at + 7 + strspn(at + 7, " \t\"'#");
        uint32_t    color = 0;
        int         count = 0;
        for (; count < 6 && digit_value(value[count]) >= 0; count++)
            color = color << 4 | digit_value(value[count]);
        if (count == 6 && digit_value(value[6]) < 0) {
            found[index] = color << 8 | 0xff;
            seen |= 1u << index;
        }
    }
    if (seen != 0xffff)
        return false;
    memcpy(colors, found, sizeof found);
    return true;
}

bool base16_read(const char *path, uint32_t colors[16]) {
    FILE *stream = fopen(path, "r");
    if (!stream)
        return false;
    bool read = stream_read(stream, colors);
    fclose(stream);
    return read;
}

bool base16_read_text(const char *text, uint32_t colors[16]) {
    FILE *stream = fmemopen((void *)text, strlen(text), "r");
    if (!stream)
        return false;
    bool read = stream_read(stream, colors);
    fclose(stream);
    return read;
}
