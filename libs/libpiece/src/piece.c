// (hole memory-map) this part not mapped yet.
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/sendfile.h>
#include <sys/stat.h>
#include <unistd.h>

#include "forms.h"
#include "piece.h"

enum { STAGED_CAPACITY = PATH_MAX + 16 };

static const char BINARIES[] = "~/.local/bin";

static bool all_write(int descriptor, const char *bytes, size_t length) {
    while (length > 0) {
        ssize_t count = write(descriptor, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return false;
        bytes += count;
        length -= (size_t)count;
    }
    return true;
}

static bool all_read(int descriptor, char *bytes, size_t length) {
    while (length > 0) {
        ssize_t count = read(descriptor, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return false;
        bytes += count;
        length -= (size_t)count;
    }
    return true;
}

// All of source into descriptor, by the kernel.
static bool all_copy(int descriptor, int source) {
    for (;;) {
        ssize_t count = sendfile(descriptor, source, nullptr, 1 << 30);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return count == 0;
    }
}

// A new file beside target, its path in staged; -1 when it cannot be made.
static int staged_open(const char *target, char staged[STAGED_CAPACITY]) {
    const char *slash = strrchr(target, '/');
    int         length = slash ? snprintf(staged, STAGED_CAPACITY, "%.*s/.%s.XXXXXX", (int)(slash - target), target, slash + 1)
                               : snprintf(staged, STAGED_CAPACITY, ".%s.XXXXXX", target);
    if (length < 0 || length >= STAGED_CAPACITY)
        return -1;
    return mkostemp(staged, O_CLOEXEC);
}

// staged, filled, synced and renamed over target with mode, so a running copy keeps its old file and a
// link at target is replaced, not followed. Removed when it was not filled or a step fails.
static bool staged_publish(int descriptor, const char *staged, const char *target, mode_t mode, bool filled) {
    bool published = filled && fchmod(descriptor, mode) == 0 && fsync(descriptor) == 0;
    published = close(descriptor) == 0 && published;
    published = published && rename(staged, target) == 0;
    if (!published) {
        int problem = errno;
        unlink(staged);
        errno = problem;
    }
    return published;
}

static bool binary_publish(const char *target) {
    int source = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (source < 0)
        return false;
    char staged[STAGED_CAPACITY];
    int  descriptor = staged_open(target, staged);
    bool published = descriptor >= 0 && staged_publish(descriptor, staged, target, 0755, all_copy(descriptor, source));
    int  problem = errno;
    close(source);
    errno = problem;
    return published;
}

char *piece_file_read(const char *path, size_t maximum, size_t *length) {
    if (!path || !length)
        return nullptr;
    int descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);  // a fifo is refused, not waited on
    if (descriptor < 0)
        return nullptr;
    struct stat status;
    char       *bytes = nullptr;
    if (fstat(descriptor, &status) == 0 && S_ISREG(status.st_mode) && (uintmax_t)status.st_size <= maximum &&
        (bytes = malloc((size_t)status.st_size + 1)) && all_read(descriptor, bytes, (size_t)status.st_size)) {
        bytes[status.st_size] = '\0';
        *length = (size_t)status.st_size;
    } else {
        free(bytes);
        bytes = nullptr;
    }
    close(descriptor);
    return bytes;
}

char *piece_text_read(const char *path, size_t maximum) {
    size_t length;
    return piece_file_read(path, maximum, &length);
}

void piece_parents_make(const char *path, mode_t mode) {
    char folder[PATH_MAX];
    if (!path || snprintf(folder, sizeof folder, "%s", path) >= (int)sizeof folder)
        return;
    for (char *slash = strchr(folder + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
        *slash = '\0';
        mkdir(folder, mode);
        *slash = '/';
    }
}

bool piece_file_publish(const char *path, const void *bytes, size_t length, mode_t mode) {
    char staged[STAGED_CAPACITY];
    if (!path || (length > 0 && !bytes))
        return false;
    int descriptor = staged_open(path, staged);
    return descriptor >= 0 && staged_publish(descriptor, staged, path, mode, all_write(descriptor, bytes, length));
}

bool piece_file_replace(const char *path, const void *bytes, size_t length) {
    char        target[PATH_MAX];
    struct stat status;
    mode_t      mode = 0644;
    if (!path)
        return false;
    if (!realpath(path, target))
        snprintf(target, sizeof target, "%s", path);  // a new file
    else if (stat(target, &status) == 0)
        mode = status.st_mode & 07777;
    return piece_file_publish(target, bytes, length, mode);
}

static bool on_path(const char *folder) {
    size_t length = strlen(folder);
    for (const char *entry = getenv("PATH"); entry && *entry;) {
        if (strncmp(entry, folder, length) == 0 && (entry[length] == ':' || entry[length] == '\0'))
            return true;
        entry = strchr(entry, ':');
        entry = entry ? entry + 1 : nullptr;
    }
    return false;
}

static int entry_remove([[maybe_unused]] const char *path, [[maybe_unused]] const struct stat *status,
                        [[maybe_unused]] int kind, [[maybe_unused]] struct FTW *walk) {
    return remove(path);
}

// A folder whole, else the file or link itself.
static bool path_remove(const char *path, const struct stat *status) {
    return S_ISDIR(status->st_mode) ? nftw(path, entry_remove, 16, FTW_DEPTH | FTW_PHYS) == 0 : unlink(path) == 0;
}

bool piece_information(const char *name, const char *version, const char *notices, const char *readme, int count,
                       char *const arguments[]) {
    if (!name || !version || !notices || !readme || !arguments || count != 2 || !arguments[1])
        return false;
    if (strcmp(arguments[1], "--version") == 0)
        printf("%s %s\n", name, version);
    else if (strcmp(arguments[1], "--license") == 0)
        fputs(notices, stdout);
    else if (strcmp(arguments[1], "--readme") == 0)
        fputs(readme, stdout);
    else
        return false;
    fflush(stdout);
    return true;
}

bool piece_install_binary(const char *name) {
    char binaries[PATH_MAX], target[PATH_MAX], running[PATH_MAX];
    if (!name)
        return false;
    if (!forms_path(BINARIES, binaries, sizeof binaries)) {
        fprintf(stderr, "%s: no $HOME, so there is nowhere to install to.\n", name);
        return false;
    }
    int length = snprintf(target, sizeof target, "%s/%s", binaries, name);
    if (length < 0 || length >= (int)sizeof target) {
        fprintf(stderr, "%s: %s/%s is too long a path.\n", name, binaries, name);
        return false;
    }
    piece_parents_make(target, 0755);
    bool installed = realpath("/proc/self/exe", running) && strcmp(running, target) == 0;
    if (!installed && !binary_publish(target)) {
        fprintf(stderr, "%s: cannot write %s (%s).\n", name, target, strerror(errno));
        return false;
    }
    printf("  %s\n", target);
    if (!on_path(binaries))
        printf("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"\n", binaries, binaries);
    fflush(stdout);
    return true;
}

bool piece_install_file(const char *name, const char *path, const char *text) {
    char target[PATH_MAX];
    if (!name || !path || !text)
        return false;
    if (!forms_path(path, target, sizeof target)) {
        fprintf(stderr, "%s: %s does not expand; is $HOME set?\n", name, path);
        return false;
    }
    piece_parents_make(target, 0755);
    if (!piece_file_publish(target, text, strlen(text), 0644)) {
        fprintf(stderr, "%s: cannot write %s (%s).\n", name, target, strerror(errno));
        return false;
    }
    printf("  %s\n", target);
    fflush(stdout);
    return true;
}

bool piece_uninstall(const char *name, const char *const paths[], size_t count) {
    if (!name || (count > 0 && !paths))
        return false;
    int removed = 0, failed = 0;
    for (size_t index = 0; index < count; index++) {
        char        path[PATH_MAX];
        struct stat status;
        if (!paths[index] || !forms_path(paths[index], path, sizeof path)) {
            fprintf(stderr, "  cannot remove %s (no $HOME)\n", paths[index] ? paths[index] : "(none)");
            failed++;
            continue;
        }
        if (lstat(path, &status) != 0)
            continue;
        if (!path_remove(path, &status)) {
            fprintf(stderr, "  cannot remove %s (%s)\n", path, strerror(errno));
            failed++;
            continue;
        }
        printf("  removed %s\n", path);
        removed++;
    }
    if (failed > 0)
        fprintf(stderr, "uninstall left files it had no rights to remove.\n");
    else if (removed == 0)
        printf("nothing of %s is here to remove.\n", name);
    else
        printf("uninstalled.\n");
    fflush(stdout);
    return failed == 0;
}
