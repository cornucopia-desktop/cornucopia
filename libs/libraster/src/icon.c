#include <ctype.h>
#include <dirent.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <strings.h>
#include <unistd.h>

#include "common.h"

// The icon theme spec's lookup at scale 1: each theme's folders that match the size, else its
// closest, then the themes it inherits, then hicolor, then /usr/share/pixmaps.

enum { THEMES_MAXIMUM = 16, SECTIONS_MAXIMUM = 2048, INHERIT_DEPTH = 8, LINE_CAPACITY = 8192 };

static const char *const extensions[] = {"png", "svg"};

typedef struct {
    char   *path;  // <base>/<theme>/<folder>
    int32_t size, scale, minimum, maximum, threshold;
    char    type;  // 'F'ixed, 'S'calable or 'T'hreshold
} Folder;

// Every loaded theme's folders, in lookup order.
typedef struct {
    Folder *folders;
    int     count, capacity;
    int     theme_ends[THEMES_MAXIMUM];  // each theme's folders end here
} FolderList;

static struct {
    char       name[NAME_MAX + 1];  // the chosen theme; empty for hicolor alone
    bool       loaded;
    FolderList found;     // the folders that exist
    FolderList declared;  // each theme's index's, as <theme>/<folder>, to look for under other bases
    char       themes[THEMES_MAXIMUM][NAME_MAX + 1];  // loaded, by name
    int        theme_count;
} state;

// line's value into value when it is `key=value`; value is left alone otherwise.
static bool key_value(const char *line, const char *key, char *value, size_t capacity) {
    size_t length = strlen(key);
    if (strncmp(line, key, length) != 0 || line[length] != '=')
        return false;
    const char *rest = line + length + 1;
    snprintf(value, capacity, "%.*s", (int)strcspn(rest, "\r\n"), rest);
    return true;
}

static void folder_add(FolderList *list, Folder folder) {
    if (list->count == list->capacity) {
        int     capacity = list->capacity ? list->capacity * 2 : 64;
        Folder *grown = realloc(list->folders, capacity * sizeof *grown);
        if (!grown) {
            free(folder.path);
            return;
        }
        list->folders = grown, list->capacity = capacity;
    }
    list->folders[list->count++] = folder;
}

static void folders_free(FolderList *list) {
    for (int index = 0; index < list->count; index++)
        free(list->folders[index].path);
    free(list->folders);
}

// Each item of a comma list, in order.
static int list_next(const char **list, char *item, size_t capacity) {
    while (**list == ',' || **list == ' ')
        (*list)++;
    size_t length = strcspn(*list, ",");
    if (!length)
        return 0;
    snprintf(item, capacity, "%.*s", (int)length, *list);
    *list += length;
    return 1;
}

static int bases(char bases[DIRECTORIES_MAXIMUM][PATH_CAPACITY]) {
    const char *home = getenv("HOME");
    int         count = 0;
    if (home)
        snprintf(bases[count++], PATH_CAPACITY, "%s/.icons", home);
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY];
    int  data_count = data_directories(data);
    for (int index = 0; index < data_count && count < DIRECTORIES_MAXIMUM; index++)
        snprintf(bases[count++], PATH_CAPACITY, "%s/icons", data[index]);
    return count;
}

static void theme_load(const char *name, int depth) {
    if (depth > INHERIT_DEPTH || state.theme_count == THEMES_MAXIMUM || strchr(name, '/'))
        return;
    for (int index = 0; index < state.theme_count; index++)
        if (strcmp(state.themes[index], name) == 0)
            return;
    char  base_paths[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY + 64];
    int   base_count = bases(base_paths);
    FILE *index_file = nullptr;
    for (int base = 0; base < base_count && !index_file; base++) {
        snprintf(path, sizeof path, "%s/%s/index.theme", base_paths[base], name);
        index_file = fopen(path, "r");
    }
    if (!index_file)
        return;

    // One pass: the folder list and inherits from [Icon Theme], every other section kept to match.
    // Static, as it is done with before the inherited themes load.
    static struct {
        Folder folder;
        char   name[NAME_MAX + 1];
    } sections[SECTIONS_MAXIMUM];
    int     section_count = 0;
    char    folders[LINE_CAPACITY] = "", scaled[LINE_CAPACITY] = "", inherits[LINE_CAPACITY] = "";
    char    line[LINE_CAPACITY];
    bool    in_theme = false;
    Folder *section = nullptr;
    while (fgets(line, sizeof line, index_file)) {
        if (line[0] == '[') {
            section = nullptr;
            in_theme = strncmp(line, "[Icon Theme]", 12) == 0;
            if (in_theme || section_count == SECTIONS_MAXIMUM)
                continue;
            snprintf(sections[section_count].name, NAME_MAX + 1, "%.*s", (int)strcspn(line + 1, "]"), line + 1);
            section = &sections[section_count++].folder;
            *section = (Folder){.scale = 1, .minimum = -1, .maximum = -1, .threshold = 2, .type = 'T'};
        } else if (in_theme) {
            key_value(line, "Directories", folders, sizeof folders);
            key_value(line, "ScaledDirectories", scaled, sizeof scaled);
            key_value(line, "Inherits", inherits, sizeof inherits);
        } else if (section) {
            char *rest = strchr(line, '=');
            int   number = rest ? atoi(rest + 1) : 0;
            if (strncmp(line, "Size=", 5) == 0)
                section->size = number;
            else if (strncmp(line, "Scale=", 6) == 0)
                section->scale = number;
            else if (strncmp(line, "MinSize=", 8) == 0)
                section->minimum = number;
            else if (strncmp(line, "MaxSize=", 8) == 0)
                section->maximum = number;
            else if (strncmp(line, "Threshold=", 10) == 0)
                section->threshold = number;
            else if (strncmp(line, "Type=", 5) == 0)
                section->type = line[5];
        }
    }
    fclose(index_file);

    snprintf(state.themes[state.theme_count], NAME_MAX + 1, "%s", name);
    const char *lists[] = {folders, scaled};
    for (int list_index = 0; list_index < 2; list_index++) {
        const char *list = lists[list_index];
        char        folder_name[PATH_CAPACITY];
        while (list_next(&list, folder_name, sizeof folder_name)) {
            int found = 0;
            while (found < section_count && strcmp(sections[found].name, folder_name) != 0)
                found++;
            if (found == section_count)
                continue;
            Folder folder = sections[found].folder;
            folder.minimum = folder.minimum < 0 ? folder.size : folder.minimum;
            folder.maximum = folder.maximum < 0 ? folder.size : folder.maximum;
            snprintf(path, sizeof path, "%s/%s", name, folder_name);
            if ((folder.path = strdup(path)))
                folder_add(&state.declared, folder);
            for (int base = 0; base < base_count; base++) {
                snprintf(path, sizeof path, "%s/%s/%s", base_paths[base], name, folder_name);
                if (access(path, X_OK) == 0 && (folder.path = strdup(path)))
                    folder_add(&state.found, folder);
            }
        }
    }
    state.found.theme_ends[state.theme_count] = state.found.count;
    state.declared.theme_ends[state.theme_count++] = state.declared.count;

    char parent[PATH_CAPACITY];
    for (const char *list = inherits; list_next(&list, parent, sizeof parent);)
        theme_load(parent, depth + 1);
}

static void themes_load(void) {
    if (state.loaded)
        return;
    state.loaded = true;
    if (state.name[0])
        theme_load(state.name, 0);
    theme_load("hicolor", 0);
}

static void themes_free(void) {
    folders_free(&state.found);
    folders_free(&state.declared);
    state = (typeof(state)){};
}

static int folder_distance(const Folder *folder, int32_t size) {
    int scale = folder->scale;
    switch (folder->type) {
    case 'F':
        return abs(folder->size * scale - size);
    case 'S':
        return size < folder->minimum * scale   ? folder->minimum * scale - size
               : size > folder->maximum * scale ? size - folder->maximum * scale
                                                : 0;
    default:
        return size < (folder->size - folder->threshold) * scale   ? folder->minimum * scale - size
               : size > (folder->size + folder->threshold) * scale ? size - folder->maximum * scale
                                                                   : 0;
    }
}

// name.png or name.svg in folder.
static bool file_find(const char *folder, const char *name, char path[PATH_CAPACITY]) {
    for (int extension = 0; extension < 2; extension++) {
        snprintf(path, PATH_CAPACITY, "%s/%s.%s", folder, name, extensions[extension]);
        if (access(path, R_OK) == 0)
            return true;
    }
    return false;
}

// The file for name among the list's folders: in the first theme that has it, from a folder of
// the size, else the closest.
static bool folders_find(const FolderList *list, const char *name, int32_t size, char path[PATH_CAPACITY]) {
    char candidate[PATH_CAPACITY];
    for (int theme = 0, first = 0; theme < state.theme_count; first = list->theme_ends[theme++]) {
        int best = -1;
        for (int index = first; index < list->theme_ends[theme]; index++) {
            int distance = folder_distance(&list->folders[index], size);
            if (best >= 0 && distance >= best)
                continue;
            if (file_find(list->folders[index].path, name, candidate)) {
                best = distance;
                memcpy(path, candidate, PATH_CAPACITY);
            }
            if (best == 0)
                return true;
        }
        if (best >= 0)
            return true;
    }
    return false;
}

static bool icon_find(const char *name, int32_t size, char path[PATH_CAPACITY]) {
    themes_load();
    return folders_find(&state.found, name, size, path) ||
           file_find("/usr/share/pixmaps", name, path);
}

void raster_icon_theme(const char *name) {
    name = name ? name : "";
    if (strcmp(name, state.name) == 0)
        return;
    themes_free();
    snprintf(state.name, sizeof state.name, "%s", name);
}

bool raster_icon_by_name(const char *name, int32_t size, raster_image *image) {
    char path[PATH_CAPACITY];
    return name[0] && !strchr(name, '/') && icon_find(name, size, path) && image_load(path, size, image);
}

// An application's own icon folder, as a tray icon's IconThemePath is: name.png or name.svg in it,
// as Electron's are, else every theme's folders under it, as GTK takes it.
bool raster_icon_by_name_in(const char *folder, const char *name, int32_t size, raster_image *image) {
    char path[PATH_CAPACITY];
    if (!name[0] || strchr(name, '/'))
        return false;
    if (file_find(folder, name, path))
        return image_load(path, size, image);
    themes_load();
    FolderList under = {0};
    for (int theme = 0, first = 0; theme < state.theme_count; first = state.declared.theme_ends[theme++]) {
        for (int index = first; index < state.declared.theme_ends[theme]; index++) {
            Folder declared = state.declared.folders[index];
            snprintf(path, PATH_CAPACITY, "%s/%s", folder, declared.path);
            if (access(path, X_OK) == 0 && (declared.path = strdup(path)))
                folder_add(&under, declared);
        }
        under.theme_ends[theme] = under.count;
    }
    bool found = folders_find(&under, name, size, path) && image_load(path, size, image);
    folders_free(&under);
    return found;
}

// The value of key in a desktop entry's [Desktop Entry] group, or false.
static bool entry_value(const char *path, const char *key, char *value, size_t capacity) {
    FILE *file = fopen(path, "r");
    if (!file)
        return false;
    char line[LINE_CAPACITY];
    bool in_entry = false, found = false;
    while (!found && fgets(line, sizeof line, file)) {
        if (line[0] == '[')
            in_entry = strncmp(line, "[Desktop Entry]", 15) == 0;
        else if (in_entry)
            found = key_value(line, key, value, capacity);
    }
    fclose(file);
    return found;
}

// The Icon= of the app's desktop entry: <app_id>.desktop, else one whose name matches in any case
// or whose StartupWMClass is the app id.
static bool app_icon(const char *app_id, char icon[PATH_CAPACITY]) {
    char data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], path[PATH_CAPACITY * 2];
    int  count = data_directories(data);
    for (int index = 0; index < count; index++) {
        snprintf(path, sizeof path, "%s/applications/%s.desktop", data[index], app_id);
        if (entry_value(path, "Icon", icon, PATH_CAPACITY))
            return true;
    }
    size_t app_length = strlen(app_id);
    for (int index = 0; index < count; index++) {
        snprintf(path, sizeof path, "%s/applications", data[index]);
        DIR *folder = opendir(path);
        if (!folder)
            continue;
        bool           found = false;
        struct dirent *entry;
        while (!found && (entry = readdir(folder))) {
            const char *extension = strrchr(entry->d_name, '.');
            if (!extension || strcmp(extension, ".desktop") != 0)
                continue;
            char wm_class[256];
            snprintf(path, sizeof path, "%s/applications/%s", data[index], entry->d_name);
            bool named = (size_t)(extension - entry->d_name) == app_length &&
                         strncasecmp(entry->d_name, app_id, app_length) == 0;
            bool classed = !named && entry_value(path, "StartupWMClass", wm_class, sizeof wm_class) &&
                           strcasecmp(wm_class, app_id) == 0;
            found = (named || classed) && entry_value(path, "Icon", icon, PATH_CAPACITY);
        }
        closedir(folder);
        if (found)
            return true;
    }
    return false;
}

bool raster_icon_by_app(const char *app_id, int32_t size, raster_image *image) {
    if (!app_id[0] || strchr(app_id, '/'))
        return false;
    char icon[PATH_CAPACITY];
    if (app_icon(app_id, icon) && (icon[0] == '/' ? image_load(icon, size, image) : raster_icon_by_name(icon, size, image)))
        return true;
    char lower[PATH_CAPACITY];
    snprintf(lower, sizeof lower, "%s", app_id);
    for (char *character = lower; *character; character++)
        *character = (char)tolower((unsigned char)*character);
    return raster_icon_by_name(app_id, size, image) || raster_icon_by_name(lower, size, image);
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

bool raster_icon_by_path(const char *path, int32_t size, raster_image *image) {
    struct stat status;
    if (size <= 0 || stat(path, &status) != 0)
        return false;
    if (S_ISDIR(status.st_mode))
        return raster_icon_by_type("inode/directory", size, image);
    return thumbnail_of(path, &status, size, image) || raster_icon_by_type(raster_type_of_name(path), size, image);
}
