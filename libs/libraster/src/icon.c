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

enum { THEMES_MAXIMUM = 16, SECTIONS_MAXIMUM = 2048, INHERIT_DEPTH = 8, LINE_CAPACITY = 8192, FOLDERS_CAPACITY = 65536 };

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
    Folder *room = items_room(list->folders, &list->capacity, list->count, sizeof *room);
    if (!room) {
        free(folder.path);
        return;
    }
    list->folders = room;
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
    static char folders[FOLDERS_CAPACITY], scaled[FOLDERS_CAPACITY], line[FOLDERS_CAPACITY];
    folders[0] = scaled[0] = '\0';
    char    inherits[LINE_CAPACITY] = "";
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
    int         next = 0;  // the section after the last found: most themes list folders in the sections' order
    for (int list_index = 0; list_index < 2; list_index++) {
        const char *list = lists[list_index];
        char        folder_name[PATH_CAPACITY];
        while (list_next(&list, folder_name, sizeof folder_name)) {
            int tried = 0;
            while (tried < section_count && strcmp(sections[(next + tried) % section_count].name, folder_name) != 0)
                tried++;
            if (tried == section_count)
                continue;
            Folder folder = sections[(next + tried) % section_count].folder;
            next = (next + tried + 1) % section_count;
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

// The file for name among the list's folders, each under base when there is one: in the first theme
// that has it, from a folder of the size, else the closest.
static bool folders_find(const FolderList *list, const char *base, const char *name, int32_t size,
                         char path[PATH_CAPACITY]) {
    char candidate[PATH_CAPACITY], under[PATH_CAPACITY * 2];
    for (int theme = 0, first = 0; theme < state.theme_count; first = list->theme_ends[theme++]) {
        if (base) {
            snprintf(under, sizeof under, "%s/%s", base, state.themes[theme]);
            if (access(under, X_OK) != 0)
                continue;
        }
        int best = -1;
        for (int index = first; index < list->theme_ends[theme]; index++) {
            int distance = folder_distance(&list->folders[index], size);
            if (best >= 0 && distance >= best)
                continue;
            const char *folder = list->folders[index].path;
            if (base) {
                snprintf(under, sizeof under, "%s/%s", base, folder);
                folder = under;
            }
            if (file_find(folder, name, candidate)) {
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
    return folders_find(&state.found, nullptr, name, size, path) ||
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
    return folders_find(&state.declared, folder, name, size, path) && image_load(path, size, image);
}

typedef struct {
    char *id, *wm_class, *icon;  // the file name without .desktop; wm_class empty for none
} DesktopEntry;

// Every desktop entry with an Icon=, in lookup order.
static struct {
    DesktopEntry   *entries;
    int             count, capacity;
    bool            loaded;
    struct timespec changed[DIRECTORIES_MAXIMUM];  // each applications folder, when it was read
} desktop;

static void desktop_entry_free(DesktopEntry *entry) {
    free(entry->id);
    free(entry->wm_class);
    free(entry->icon);
}

// Adds the entry at path, named file_name, when its [Desktop Entry] group has an Icon=.
static void desktop_entry_add(const char *path, const char *file_name) {
    FILE *file = fopen(path, "r");
    if (!file)
        return;
    char line[LINE_CAPACITY], icon[PATH_CAPACITY], wm_class[256] = "";
    bool in_entry = false, has_icon = false, has_class = false;
    while (!(has_icon && has_class) && fgets(line, sizeof line, file)) {
        if (line[0] == '[')
            in_entry = strncmp(line, "[Desktop Entry]", 15) == 0;
        else if (in_entry && !has_icon && key_value(line, "Icon", icon, sizeof icon))
            has_icon = true;
        else if (in_entry && !has_class)
            has_class = key_value(line, "StartupWMClass", wm_class, sizeof wm_class);
    }
    fclose(file);
    if (!has_icon)
        return;
    DesktopEntry *room = items_room(desktop.entries, &desktop.capacity, desktop.count, sizeof *room);
    if (!room)
        return;
    desktop.entries = room;
    DesktopEntry entry = {strndup(file_name, strlen(file_name) - strlen(".desktop")), strdup(wm_class), strdup(icon)};
    if (entry.id && entry.wm_class && entry.icon)
        desktop.entries[desktop.count++] = entry;
    else
        desktop_entry_free(&entry);
}

// Reads every entry once, and again when an applications folder changed, as an install does.
static void desktop_load(void) {
    char            data[DIRECTORIES_MAXIMUM][PATH_CAPACITY], folders[DIRECTORIES_MAXIMUM][PATH_CAPACITY + 16];
    struct timespec changed[DIRECTORIES_MAXIMUM] = {0};
    int             count = data_directories(data);
    for (int index = 0; index < count; index++) {
        struct stat status;
        snprintf(folders[index], sizeof folders[index], "%s/applications", data[index]);
        if (stat(folders[index], &status) == 0)
            changed[index] = status.st_mtim;
    }
    if (desktop.loaded && memcmp(changed, desktop.changed, sizeof changed) == 0)
        return;
    for (int index = 0; index < desktop.count; index++)
        desktop_entry_free(&desktop.entries[index]);
    desktop.count = 0, desktop.loaded = true;
    memcpy(desktop.changed, changed, sizeof changed);
    for (int index = 0; index < count; index++) {
        DIR *folder = opendir(folders[index]);
        if (!folder)
            continue;
        for (struct dirent *file; (file = readdir(folder));) {
            char        path[PATH_CAPACITY * 2];
            const char *extension = strrchr(file->d_name, '.');
            if (!extension || strcmp(extension, ".desktop") != 0)
                continue;
            snprintf(path, sizeof path, "%s/%s", folders[index], file->d_name);
            desktop_entry_add(path, file->d_name);
        }
        closedir(folder);
    }
}

// The Icon= of the app's desktop entry: <app_id>.desktop, else one whose name matches in any case
// or whose StartupWMClass is the app id. nullptr for none.
static const char *app_icon(const char *app_id) {
    desktop_load();
    for (int index = 0; index < desktop.count; index++)
        if (strcmp(desktop.entries[index].id, app_id) == 0)
            return desktop.entries[index].icon;
    for (int index = 0; index < desktop.count; index++)
        if (strcasecmp(desktop.entries[index].id, app_id) == 0 ||
            strcasecmp(desktop.entries[index].wm_class, app_id) == 0)
            return desktop.entries[index].icon;
    return nullptr;
}

bool raster_icon_by_app(const char *app_id, int32_t size, raster_image *image) {
    if (!app_id[0] || strchr(app_id, '/'))
        return false;
    const char *icon = app_icon(app_id);
    if (icon && (icon[0] == '/' ? image_load(icon, size, image) : raster_icon_by_name(icon, size, image)))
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
    const char *icon = type_icon(type), *generic = type_generic_icon(type);
    if (icon && raster_icon_by_name(icon, size, image))
        return true;
    char name[GLOB_CAPACITY];
    snprintf(name, sizeof name, "%s", type);
    for (char *slash = strchr(name, '/'); slash; slash = strchr(slash, '/'))
        *slash = '-';
    if (raster_icon_by_name(name, size, image))
        return true;
    if (generic && raster_icon_by_name(generic, size, image))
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
