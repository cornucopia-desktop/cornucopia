#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "md5.h"
#include "stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include "common.h"
#include "forms.h"
#include "piece.h"

enum { THUMBNAIL_SOURCE_PIXELS_MAXIMUM = 1 << 26 };  // 256 MiB decoded
enum { THUMBNAIL_FILE_MAXIMUM = 64 << 20 };  // bytes of a cached thumbnail read

static const struct {
    const char *folder;
    int32_t     size;
} folders[] = {{"normal", 128}, {"large", 256}, {"x-large", 512}, {"xx-large", 1024}};
enum { FOLDER_COUNT = sizeof folders / sizeof folders[0] };

// MD5 of text, as hex digits; the thumbnail spec names files by it.
static void md5_hex(const char *text, char hex[MD5_DIGEST_STRING_LENGTH]) {
    MD5_CTX context;
    uint8_t digest[MD5_DIGEST_LENGTH];
    MD5Init(&context);
    MD5Update(&context, (const uint8_t *)text, strlen(text));
    MD5Final(digest, &context);
    for (int byte = 0; byte < MD5_DIGEST_LENGTH; byte++)
        snprintf(hex + byte * 2, 3, "%02x", digest[byte]);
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

// <cache>/thumbnails, from forms_path; false with no HOME.
static bool thumbnails_home(char thumbnails[PATH_CAPACITY]) {
    return forms_path("~/.cache/thumbnails", thumbnails, PATH_CAPACITY);
}

// The spec's name: <cache>/thumbnails/<folder>/<md5 of uri>.png.
static void thumbnail_path(const char *thumbnails, const char *folder, const char *uri, char path[PATH_CAPACITY * 2]) {
    char hex[MD5_DIGEST_STRING_LENGTH];
    md5_hex(uri, hex);
    snprintf(path, PATH_CAPACITY * 2, "%s/%s/%s.png", thumbnails, folder, hex);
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
    char thumbnails[PATH_CAPACITY];
    if (!thumbnails_home(thumbnails))
        return false;
    for (int index = folder_for(size); index < FOLDER_COUNT; index++) {
        char thumbnail[PATH_CAPACITY * 2], text[32];
        thumbnail_path(thumbnails, folders[index].folder, uri, thumbnail);
        size_t         length;
        unsigned char *bytes = (unsigned char *)piece_file_read(thumbnail, THUMBNAIL_FILE_MAXIMUM, &length);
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

// piece_file_publish without the sync: a thumbnail a crash cuts short is only made again.
static void file_publish(const char *path, const unsigned char *bytes, size_t length) {
    char staged[PATH_CAPACITY * 2 + 8];
    snprintf(staged, sizeof staged, "%s.XXXXXX", path);
    int descriptor = mkostemp(staged, O_CLOEXEC);  // 0600
    if (descriptor < 0)
        return;
    FILE *file = fdopen(descriptor, "w");
    if (!file)
        close(descriptor);
    bool written = file && fwrite(bytes, 1, length, file) == length;
    written = file && fclose(file) == 0 && written;
    if (!written || rename(staged, path) != 0)
        unlink(staged);
}

// Through a temporary file and a rename, so no reader sees half a thumbnail; 0600 in 0700 folders,
// as the spec has it. Not for relative paths (the URI would be wrong) or files inside the cache
// (thumbnails of thumbnails pile up).
static void thumbnail_write(const char *path, const char *uri, const char *folder, const unsigned char *png,
                            size_t length) {
    char thumbnails[PATH_CAPACITY], target[PATH_CAPACITY * 2];
    if (path[0] != '/' || !thumbnails_home(thumbnails))
        return;
    size_t root = strlen(thumbnails);
    if (strncmp(path, thumbnails, root) == 0 && path[root] == '/')
        return;
    thumbnail_path(thumbnails, folder, uri, target);
    piece_parents_make(target, 0700);
    file_publish(target, png, length);
}

int32_t thumbnail_made_size(int32_t size) {
    return folders[folder_for(size)].size;
}

bool thumbnail_store(const char *path, const struct stat *status, int32_t size, raster_image *made,
                     raster_image *image) {
    char uri[PATH_CAPACITY * 3], mtime_text[32];
    path_uri(path, uri, sizeof uri);
    snprintf(mtime_text, sizeof mtime_text, "%lld", (long long)status->st_mtime);
    const char *const text[][2] = {{"Thumb::URI", uri}, {"Thumb::MTime", mtime_text}};
    size_t            length;
    unsigned char    *png = png_with_text(made, text, 2, &length);
    if (png)
        thumbnail_write(path, uri, folders[folder_for(size)].folder, png, length);  // where a read at size looks first
    free(png);
    unsigned char *pixels = (unsigned char *)made->pixels;
    made->pixels = nullptr;
    return pixels_fit(pixels, made->width, made->height, size, image);
}

// From the image, at its folder's size or its own when smaller (never scaled up). None for an
// image too large to decode.
static bool thumbnail_make(const char *path, const struct stat *status, int32_t size, raster_image *image) {
    int     width, height, channels;
    int32_t made_size = thumbnail_made_size(size);
    if (stbi_info(path, &width, &height, &channels) || dds_info(path, &width, &height)) {
        if ((int64_t)width * height > THUMBNAIL_SOURCE_PIXELS_MAXIMUM)
            return false;
        if ((width > height ? width : height) < made_size)
            made_size = width > height ? width : height;
    }
    raster_image made;
    return image_load(path, made_size, &made) && thumbnail_store(path, status, size, &made, image);
}

bool thumbnail_of(const char *path, const struct stat *status, int32_t size, raster_image *image) {
    if (size <= 0 || !S_ISREG(status->st_mode))
        return false;
    char uri[PATH_CAPACITY * 3];
    path_uri(path, uri, sizeof uri);
    return thumbnail_read(uri, status->st_mtime, size, image) ||
           (strncmp(raster_type_of_name(path), "image/", 6) == 0 && thumbnail_make(path, status, size, image));
}
