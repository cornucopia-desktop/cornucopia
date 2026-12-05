#include <fnmatch.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "common.h"

typedef struct {
    int32_t weight;
    bool    case_sensitive;
    char   *type, *pattern;
} Glob;

static Glob          *globs;
static int            glob_count;
static pthread_once_t globs_once = PTHREAD_ONCE_INIT;  // read once, then only looked at, from any thread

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
const char *raster_type_of_name(const char *name) {
    pthread_once(&globs_once, globs_load);
    const char *file_name = strrchr(name, '/') ? strrchr(name, '/') + 1 : name, *type = "application/octet-stream";
    int32_t     weight = -1;
    size_t      length = 0;
    for (int index = 0; index < glob_count; index++) {
        const Glob *glob = &globs[index];
        if (!glob->type || !glob->pattern || glob->weight < weight ||
            (glob->weight == weight && strlen(glob->pattern) <= length))
            continue;
        if (fnmatch(glob->pattern, file_name, glob->case_sensitive ? 0 : FNM_CASEFOLD) == 0)
            type = glob->type, weight = glob->weight, length = strlen(glob->pattern);
    }
    return type;
}

// key's value in a `key:value` file of the mime database, or false.
bool mime_pair(const char *file_name, const char *key, char *value, size_t capacity) {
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
