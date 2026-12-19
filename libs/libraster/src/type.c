#include <ctype.h>
#include <fnmatch.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "common.h"

typedef struct Glob Glob;
struct Glob {
    int32_t weight;
    bool    case_sensitive;
    char   *type, *pattern;
    size_t  length;  // the pattern's
    Glob   *next;    // in its bucket, or in wild
};

enum { BUCKET_COUNT = 4096 };

static Glob          *globs;  // in the files' order
static int            glob_count;
static Glob          *buckets[BUCKET_COUNT];  // whole names and `*.suffix`, by their text after the *
static Glob          *wild;                   // the few others, each tried on every name
static pthread_once_t globs_once = PTHREAD_ONCE_INIT;  // read once, then only looked at, from any thread

typedef struct {
    char *type, *icon;
} TypeIcon;

typedef struct {
    TypeIcon *icons;
    int       count, capacity;
} IconTable;

static IconTable      own_icons, generic_icons;
static pthread_once_t icons_once = PTHREAD_ONCE_INIT;

void *items_room(void *items, int *capacity, int count, size_t item_size) {
    if (count < *capacity)
        return items;
    int   larger = *capacity ? *capacity * 2 : 64;
    void *grown = realloc(items, larger * item_size);
    if (grown)
        *capacity = larger;
    return grown;
}

// FNV-1a, case ignored.
static Glob **bucket_of(const char *text) {
    uint32_t hash = 2166136261u;
    for (; *text; text++)
        hash = (hash ^ (uint32_t)tolower((unsigned char)*text)) * 16777619u;
    return &buckets[hash % BUCKET_COUNT];
}

static void globs_index(void) {
    for (int index = 0; index < glob_count; index++) {
        Glob       *glob = &globs[index];
        const char *text = strncmp(glob->pattern, "*.", 2) == 0 ? glob->pattern + 1 : glob->pattern;
        Glob      **chain = strpbrk(text, "*?[\\") ? &wild : bucket_of(text);
        glob->next = *chain;
        *chain = glob;
    }
}

static void globs_load(void) {
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY + 16], line[GLOB_CAPACITY];
    int  count = data_directories(data), capacity = 0;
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
            Glob *room = items_room(globs, &capacity, glob_count, sizeof *globs);
            if (!room)
                break;
            globs = room;
            Glob glob = {.weight = atoi(line), .case_sensitive = flags && strstr(flags, "cs"),
                         .type = strdup(type), .pattern = strdup(pattern), .length = strlen(pattern)};
            if (!glob.type || !glob.pattern) {
                free(glob.type);
                free(glob.pattern);
                break;
            }
            globs[glob_count++] = glob;
        }
        if (file)
            fclose(file);
    }
    globs_index();  // once globs no longer moves
}

// The heavier, then the longer, then the first in the files.
static bool glob_beats(const Glob *glob, const Glob *best) {
    if (!best || glob->weight != best->weight)
        return !best || glob->weight > best->weight;
    return glob->length != best->length ? glob->length > best->length : glob < best;
}

static const Glob *chain_best(const Glob *chain, const char *file_name, const Glob *best) {
    for (const Glob *glob = chain; glob; glob = glob->next)
        if (glob_beats(glob, best) &&
            fnmatch(glob->pattern, file_name, glob->case_sensitive ? 0 : FNM_CASEFOLD) == 0)
            best = glob;
    return best;
}

// shared-mime-info by name only.
const char *raster_type_of_name(const char *name) {
    pthread_once(&globs_once, globs_load);
    const char *slash = strrchr(name, '/'), *file_name = slash ? slash + 1 : name;
    const Glob *best = chain_best(wild, file_name, nullptr);
    best = chain_best(*bucket_of(file_name), file_name, best);
    for (const char *dot = strchr(file_name, '.'); dot; dot = strchr(dot + 1, '.'))
        best = chain_best(*bucket_of(dot), file_name, best);
    return best ? best->type : "application/octet-stream";
}

// Each `type:icon` line of the mime database's file_name, the first data directory's first.
static void icon_table_load(IconTable *table, const char *file_name) {
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY + 32], line[GLOB_CAPACITY];
    int  count = data_directories(data);
    for (int index = 0; index < count; index++) {
        snprintf(path, sizeof path, "%s/mime/%s", data[index], file_name);
        FILE *file = fopen(path, "r");
        while (file && fgets(line, sizeof line, file)) {
            line[strcspn(line, "\r\n")] = 0;
            char     *icon = strchr(line, ':');
            TypeIcon *room = icon ? items_room(table->icons, &table->capacity, table->count, sizeof *room) : nullptr;
            if (!room)
                continue;
            table->icons = room;
            *icon++ = 0;
            TypeIcon added = {strdup(line), strdup(icon)};
            if (added.type && added.icon) {
                table->icons[table->count++] = added;
            } else {
                free(added.type);
                free(added.icon);
            }
        }
        if (file)
            fclose(file);
    }
}

static void icons_load(void) {
    icon_table_load(&own_icons, "icons");
    icon_table_load(&generic_icons, "generic-icons");
}

static const char *icon_table_find(const IconTable *table, const char *type) {
    pthread_once(&icons_once, icons_load);
    for (int index = 0; index < table->count; index++)
        if (strcmp(table->icons[index].type, type) == 0)
            return table->icons[index].icon;
    return nullptr;
}

const char *type_icon(const char *type) {
    return icon_table_find(&own_icons, type);
}

const char *type_generic_icon(const char *type) {
    return icon_table_find(&generic_icons, type);
}
