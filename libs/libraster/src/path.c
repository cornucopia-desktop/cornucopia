#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include "common.h"

enum { GLOB_CAPACITY = 512, THUMBNAIL_SOURCE_PIXELS_MAXIMUM = 1 << 26 };  // 256 MiB decoded

static const struct {
    const char *folder;
    int32_t     size;
} folders[] = {{"normal", 128}, {"large", 256}, {"x-large", 512}, {"xx-large", 1024}};
enum { FOLDER_COUNT = sizeof folders / sizeof folders[0] };

typedef struct {
    int32_t weight;
    bool    case_sensitive;
    char   *type, *pattern;
} Glob;

static Glob          *globs;
static int            glob_count;
static pthread_once_t globs_once = PTHREAD_ONCE_INIT;  // read once, then only looked at, from any thread

// MD5 (RFC 1321) of text, as 32 hex digits; the thumbnail spec names files by it.
static void md5_hex(const char *text, char hex[33]) {
    static const uint32_t constants[64] = {
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391};
    static const int shifts[16] = {7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21};
    uint64_t         length = strlen(text);
    size_t           padded = (length + 8) / 64 * 64 + 64;
    unsigned char   *message = calloc(padded, 1);
    if (!message) {
        hex[0] = 0;
        return;
    }
    memcpy(message, text, length);
    message[length] = 0x80;
    for (int byte = 0; byte < 8; byte++)
        message[padded - 8 + byte] = (unsigned char)(length * 8 >> (byte * 8));
    uint32_t state[4] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476};
    for (size_t block = 0; block < padded; block += 64) {
        uint32_t words[16];
        for (int word = 0; word < 16; word++)
            words[word] = (uint32_t)message[block + word * 4] | (uint32_t)message[block + word * 4 + 1] << 8 |
                          (uint32_t)message[block + word * 4 + 2] << 16 | (uint32_t)message[block + word * 4 + 3] << 24;
        uint32_t first = state[0], second = state[1], third = state[2], fourth = state[3];
        for (int step = 0; step < 64; step++) {
            uint32_t mixed;
            int      word;
            switch (step / 16) {
            case 0: mixed = (second & third) | (~second & fourth), word = step; break;
            case 1: mixed = (fourth & second) | (~fourth & third), word = (5 * step + 1) % 16; break;
            case 2: mixed = second ^ third ^ fourth, word = (3 * step + 5) % 16; break;
            default: mixed = third ^ (second | ~fourth), word = 7 * step % 16; break;
            }
            uint32_t sum = first + mixed + constants[step] + words[word];
            int      shift = shifts[step / 16 * 4 + step % 4];
            first = fourth, fourth = third, third = second;
            second += sum << shift | sum >> (32 - shift);
        }
        state[0] += first, state[1] += second, state[2] += third, state[3] += fourth;
    }
    free(message);
    for (int byte = 0; byte < 16; byte++)
        snprintf(hex + byte * 2, 3, "%02x", state[byte / 4] >> (byte % 4 * 8) & 0xff);
}

// file:// and the path escaped as GLib escapes it, so the name matches the one others wrote.
static void path_uri(const char *path, char *uri, size_t capacity) {
    static const char kept[] = "!$&'()*+,-./:=@_~";
    size_t            length = snprintf(uri, capacity, "file://");
    for (const unsigned char *at = (const unsigned char *)path; *at && length + 4 < capacity; at++) {
        bool plain = (*at >= 'a' && *at <= 'z') || (*at >= 'A' && *at <= 'Z') || (*at >= '0' && *at <= '9') ||
                     (*at && strchr(kept, *at));
        length += plain ? snprintf(uri + length, capacity - length, "%c", *at)
                        : snprintf(uri + length, capacity - length, "%%%02X", *at);
    }
}

// The value of a PNG's tEXt chunk named key, or 0.
static const char *png_text(const unsigned char *bytes, size_t length, const char *key, char *value, size_t capacity) {
    size_t key_length = strlen(key);
    for (size_t at = 8; at + 12 <= length;) {
        uint32_t chunk = (uint32_t)bytes[at] << 24 | bytes[at + 1] << 16 | bytes[at + 2] << 8 | bytes[at + 3];
        const unsigned char *type = bytes + at + 4, *data = bytes + at + 8;
        if (chunk > length - at - 12 || memcmp(type, "IEND", 4) == 0)
            break;
        if (memcmp(type, "tEXt", 4) == 0 && chunk > key_length && memcmp(data, key, key_length + 1) == 0) {
            snprintf(value, capacity, "%.*s", (int)(chunk - key_length - 1), data + key_length + 1);
            return value;
        }
        at += 12 + chunk;
    }
    return nullptr;
}

static unsigned char *file_load(const char *path, size_t *length) {
    FILE *file = fopen(path, "rb");
    if (!file)
        return nullptr;
    unsigned char *bytes = nullptr;
    long           size;
    if (fseek(file, 0, SEEK_END) == 0 && (size = ftell(file)) > 0 && fseek(file, 0, SEEK_SET) == 0 &&
        (bytes = malloc(size)) && fread(bytes, 1, size, file) == (size_t)size) {
        *length = size;
    } else {
        free(bytes);
        bytes = nullptr;
    }
    fclose(file);
    return bytes;
}

static void big_endian(unsigned char *at, uint32_t value) {
    for (int byte = 0; byte < 4; byte++)
        at[byte] = (unsigned char)(value >> (24 - byte * 8));
}

// image as PNG bytes with a tEXt chunk for each key and value, right after IHDR; free() them.
static unsigned char *png_with_text(const raster_image *image, const char *const text[][2], int text_count,
                                    size_t *length) {
    enum { HEADER_END = 8 + 12 + 13 };  // the signature, then IHDR
    int            encoded_length;
    unsigned char *encoded = stbi_write_png_to_mem((const unsigned char *)image->pixels, image->width * 4,
                                                   image->width, image->height, 4, &encoded_length);
    if (!encoded)
        return nullptr;
    size_t total = encoded_length;
    for (int index = 0; index < text_count; index++)
        total += 12 + strlen(text[index][0]) + 1 + strlen(text[index][1]);
    unsigned char *bytes = malloc(total);
    if (bytes) {
        memcpy(bytes, encoded, HEADER_END);
        size_t at = HEADER_END;
        for (int index = 0; index < text_count; index++) {
            size_t   key_length = strlen(text[index][0]) + 1, value_length = strlen(text[index][1]);
            uint32_t data_length = key_length + value_length;
            big_endian(bytes + at, data_length);
            memcpy(bytes + at + 4, "tEXt", 4);
            memcpy(bytes + at + 8, text[index][0], key_length);
            memcpy(bytes + at + 8 + key_length, text[index][1], value_length);
            big_endian(bytes + at + 8 + data_length, stbiw__crc32(bytes + at + 4, data_length + 4));
            at += 12 + data_length;
        }
        memcpy(bytes + at, encoded + HEADER_END, encoded_length - HEADER_END);
        *length = total;
    }
    free(encoded);
    return bytes;
}

// $XDG_CACHE_HOME, else ~/.cache; false with neither.
static bool cache_home(char cache[PATH_CAPACITY]) {
    const char *xdg = getenv("XDG_CACHE_HOME"), *home = getenv("HOME");
    if (xdg && xdg[0])
        snprintf(cache, PATH_CAPACITY, "%s", xdg);
    else if (home)
        snprintf(cache, PATH_CAPACITY, "%s/.cache", home);
    else
        return false;
    return true;
}

// The spec's name: <cache>/thumbnails/<folder>/<md5 of uri>.png.
static void thumbnail_path(const char *cache, const char *folder, const char *uri, char path[PATH_CAPACITY * 2]) {
    char hex[33];
    md5_hex(uri, hex);
    snprintf(path, PATH_CAPACITY * 2, "%s/thumbnails/%s/%s.png", cache, folder, hex);
}

// The first folder at or above size, else the largest.
static int folder_for(int32_t size) {
    int index = 0;
    while (index < FOLDER_COUNT - 1 && folders[index].size < size)
        index++;
    return index;
}

// From the shared cache: the folder at or above size first, then larger, never smaller, which would
// show blurred; only a thumbnail whose Thumb::MTime is the file's.
static bool thumbnail_read(const char *uri, int64_t mtime, int32_t size, raster_image *image) {
    char cache[PATH_CAPACITY];
    if (!cache_home(cache))
        return false;
    for (int index = folder_for(size); index < FOLDER_COUNT; index++) {
        char thumbnail[PATH_CAPACITY * 2], text[32];
        thumbnail_path(cache, folders[index].folder, uri, thumbnail);
        size_t         length;
        unsigned char *bytes = file_load(thumbnail, &length);
        if (!bytes)
            continue;
        bool fresh = png_text(bytes, length, "Thumb::MTime", text, sizeof text) && strtoll(text, nullptr, 10) == mtime;
        bool ok = fresh && image_from_memory(bytes, length, size, image);
        free(bytes);
        if (ok)
            return true;
    }
    return false;
}

// Through a temporary file and a rename, so no reader sees half a thumbnail. Not for relative
// paths (the URI would be wrong) or files inside the cache (thumbnails of thumbnails pile up).
static void thumbnail_write(const char *path, const char *uri, const char *folder, const unsigned char *png,
                            size_t length) {
    char cache[PATH_CAPACITY], target[PATH_CAPACITY * 2], temporary[PATH_CAPACITY * 2];
    if (path[0] != '/' || !cache_home(cache))
        return;
    thumbnail_path(cache, folder, uri, target);
    size_t root = strlen(cache) + sizeof "/thumbnails/" - 1;
    if (strncmp(path, target, root) == 0)
        return;
    for (char *slash = target + strlen(cache); slash; slash = strchr(slash + 1, '/')) {
        *slash = 0;
        mkdir(target, 0700);
        *slash = '/';
    }
    snprintf(temporary, sizeof temporary, "%.*s/.cornucopia-XXXXXX", (int)(strrchr(target, '/') - target), target);
    int descriptor = mkstemp(temporary);
    if (descriptor < 0)
        return;
    fcntl(descriptor, F_SETFD, FD_CLOEXEC);
    size_t written = 0;
    while (written < length) {
        ssize_t count = write(descriptor, png + written, length - written);
        if (count > 0)
            written += (size_t)count;
        else if (count == 0 || errno != EINTR)
            break;
    }
    close(descriptor);
    if (written != length || rename(temporary, target) != 0)
        unlink(temporary);
}

// From the image, at its folder's size or its own when smaller (never scaled up), and stored in
// the shared cache with Thumb::URI and Thumb::MTime so other programs take it too. None for an
// image too large to decode.
static bool thumbnail_make(const char *path, const char *uri, int64_t mtime, int32_t size, raster_image *image) {
    int     folder = folder_for(size), width, height, channels;
    int32_t made_size = folders[folder].size;
    if (stbi_info(path, &width, &height, &channels) || dds_info(path, &width, &height)) {
        if ((int64_t)width * height > THUMBNAIL_SOURCE_PIXELS_MAXIMUM)
            return false;
        if ((width > height ? width : height) < made_size)
            made_size = width > height ? width : height;
    }
    raster_image made;
    if (!image_load(path, made_size, &made))
        return false;
    char mtime_text[32];
    snprintf(mtime_text, sizeof mtime_text, "%lld", (long long)mtime);
    const char *const text[][2] = {{"Thumb::URI", uri}, {"Thumb::MTime", mtime_text}};
    size_t            length;
    unsigned char    *png = png_with_text(&made, text, 2, &length);
    raster_free(&made);
    if (!png)
        return false;
    thumbnail_write(path, uri, folders[folder].folder, png, length);
    bool ok = image_from_memory(png, length, size, image);
    free(png);
    return ok;
}

static void globs_load(void) {
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY + 16], line[GLOB_CAPACITY];
    int  count = data_directories(data);
    for (int index = 0; index < count; index++) {
        snprintf(path, sizeof path, "%s/mime/globs2", data[index]);
        FILE *file = fopen(path, "r");
        while (file && fgets(line, sizeof line, file)) {
            line[strcspn(line, "\r\n")] = 0;
            char *type = strchr(line, ':'), *pattern = type ? strchr(type + 1, ':') : nullptr;
            if (line[0] == '#' || !pattern || strcmp(pattern + 1, "__NOGLOBS__") == 0)
                continue;
            *type++ = 0, *pattern++ = 0;
            char *flags = strchr(pattern, ':');
            if (flags)
                *flags++ = 0;
            Glob *grown = realloc(globs, (glob_count + 1) * sizeof *globs);
            if (!grown)
                break;
            globs = grown;
            globs[glob_count++] = (Glob){
                .weight = atoi(line), .case_sensitive = flags && strstr(flags, "cs"),
                .type = strdup(type), .pattern = strdup(pattern)};
        }
        if (file)
            fclose(file);
    }
}

// shared-mime-info by name only: the heaviest glob that matches, the longest on a tie.
static const char *mime_type(const char *path) {
    pthread_once(&globs_once, globs_load);
    const char *name = strrchr(path, '/') ? strrchr(path, '/') + 1 : path, *type = "application/octet-stream";
    int32_t     weight = -1;
    size_t      length = 0;
    for (int index = 0; index < glob_count; index++) {
        const Glob *glob = &globs[index];
        if (!glob->type || !glob->pattern || glob->weight < weight ||
            (glob->weight == weight && strlen(glob->pattern) <= length))
            continue;
        if (fnmatch(glob->pattern, name, glob->case_sensitive ? 0 : FNM_CASEFOLD) == 0)
            type = glob->type, weight = glob->weight, length = strlen(glob->pattern);
    }
    return type;
}

// key's value in a `key:value` file of the mime database, or false.
static bool mime_pair(const char *file_name, const char *key, char *value, size_t capacity) {
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY + 32], line[GLOB_CAPACITY];
    int  count = data_directories(data);
    size_t key_length = strlen(key);
    for (int index = 0; index < count; index++) {
        snprintf(path, sizeof path, "%s/mime/%s", data[index], file_name);
        FILE *file = fopen(path, "r");
        bool  found = false;
        while (file && !found && fgets(line, sizeof line, file))
            if ((found = strncmp(line, key, key_length) == 0 && line[key_length] == ':'))
                snprintf(value, capacity, "%.*s", (int)strcspn(line + key_length + 1, "\r\n"), line + key_length + 1);
        if (file)
            fclose(file);
        if (found)
            return true;
    }
    return false;
}

// The mime database's icon for the type, then the type's own name, its generic icon, then
// <media>-x-generic.
bool raster_icon_by_type(const char *type, int32_t size, raster_image *image) {
    char name[GLOB_CAPACITY];
    if (mime_pair("icons", type, name, sizeof name) && raster_icon_by_name(name, size, image))
        return true;
    snprintf(name, sizeof name, "%s", type);
    for (char *slash = strchr(name, '/'); slash; slash = strchr(slash, '/'))
        *slash = '-';
    if (raster_icon_by_name(name, size, image))
        return true;
    if (mime_pair("generic-icons", type, name, sizeof name) && raster_icon_by_name(name, size, image))
        return true;
    snprintf(name, sizeof name, "%.*s-x-generic", (int)strcspn(type, "/"), type);
    return raster_icon_by_name(name, size, image);
}

const char *raster_type_of_name(const char *name) {
    return mime_type(name);
}

// A thumbnail for a regular file whose stat is status.
static bool thumbnail_of(const char *path, const struct stat *status, int32_t size, raster_image *image) {
    if (size <= 0 || !S_ISREG(status->st_mode))
        return false;
    char uri[PATH_CAPACITY * 3];
    path_uri(path, uri, sizeof uri);
    return thumbnail_read(uri, status->st_mtime, size, image) ||
           (strncmp(mime_type(path), "image/", 6) == 0 && thumbnail_make(path, uri, status->st_mtime, size, image));
}

bool raster_thumbnail(const char *path, int32_t size, raster_image *image) {
    struct stat status;
    return stat(path, &status) == 0 && thumbnail_of(path, &status, size, image);
}

bool raster_icon_by_path(const char *path, int32_t size, raster_image *image) {
    struct stat status;
    if (size <= 0 || stat(path, &status) != 0)
        return false;
    if (S_ISDIR(status.st_mode))
        return raster_icon_by_type("inode/directory", size, image);
    return thumbnail_of(path, &status, size, image) || raster_icon_by_type(mime_type(path), size, image);
}
