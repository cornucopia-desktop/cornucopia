#include <dirent.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/futex.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "sc2_fields.h"

static_assert(offsetof(sc2_fields, fields) == 4096, "fields start on a page");

enum { READ_TRIES = 100000 };  // an app stopped mid-write reads as missing, not as a hang

typedef struct {
    int32_t pid, parent;
} Process;

static void (*wake)(void);  // runs one tick of the app
static char fields_copy[SC2_FIELDS_CAPACITY + 1];
static char inbox_copy[SC2_INBOX_CAPACITY + 1];

static _Atomic uint32_t *atomic_word(uint32_t *word) {
    return (_Atomic uint32_t *)word;
}

static void futex_wait(uint32_t *word, uint32_t expected) {
    syscall(SYS_futex, word, FUTEX_WAIT, expected, nullptr, nullptr, 0);
}

static void futex_wake(uint32_t *word) {
    syscall(SYS_futex, word, FUTEX_WAKE, INT_MAX, nullptr, nullptr, 0);
}

// The same sequence rule as sc2's regions: odd while the one writer writes.
static void sequence_write_step(uint32_t *sequence) {
    atomic_store_explicit(atomic_word(sequence), atomic_load_explicit(atomic_word(sequence), memory_order_relaxed) + 1,
                          memory_order_release);
    atomic_thread_fence(memory_order_release);
}

// name's pair in pairs, or 0.
static char *pair_find(char *pairs, uint32_t length, const char *name) {
    size_t name_length = strlen(name);
    char  *end = pairs + length;
    for (char *pair = pairs; pair < end; pair += strnlen(pair, end - pair) + 1)
        if ((size_t)(end - pair) > name_length && memcmp(pair, name, name_length) == 0 && pair[name_length] == '=')
            return pair;
    return nullptr;
}

// Wakes the app's tick when a line arrives, then sleeps until the app takes it.
static void *inbox_watch(void *argument) {
    sc2_fields *fields = argument;
    for (;;) {
        uint32_t length = atomic_load(atomic_word(&fields->inbox_length));
        if (length)
            wake();
        futex_wait(&fields->inbox_length, length);
    }
    return nullptr;
}

sc2_fields *sc2_fields_open(void (*app_wake)(void)) {
    if (!app_wake)
        return nullptr;
    int memory_file = memfd_create("sc2-fields", MFD_CLOEXEC);  // kept open: plumer finds it in /proc
    if (memory_file < 0)
        return nullptr;
    sc2_fields *fields = MAP_FAILED;
    if (ftruncate(memory_file, sizeof *fields) == 0)
        fields = mmap(nullptr, sizeof *fields, PROT_READ | PROT_WRITE, MAP_SHARED, memory_file, 0);
    if (fields == MAP_FAILED) {
        close(memory_file);
        return nullptr;
    }
    fields->magic = SC2_FIELDS_MAGIC;
    fields->version = SC2_FIELDS_VERSION;
    wake = app_wake;
    sigset_t all, kept;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &kept);  // the app's signals never land on the watcher
    pthread_t watcher;
    if (pthread_create(&watcher, nullptr, inbox_watch, fields) == 0)
        pthread_detach(watcher);
    pthread_sigmask(SIG_SETMASK, &kept, nullptr);
    return fields;
}

int sc2_fields_set(sc2_fields *fields, const char *name, const char *value) {
    char *pair = pair_find(fields->fields, fields->fields_length, name);
    if (pair && value && strcmp(pair + strlen(name) + 1, value) == 0)
        return 1;
    size_t pair_length = strlen(name) + 1 + (value ? strlen(value) : 0) + 1;
    sequence_write_step(&fields->sequence);
    if (pair) {
        size_t old_length = strlen(pair) + 1;
        memmove(pair, pair + old_length, fields->fields + fields->fields_length - (pair + old_length));
        fields->fields_length -= old_length;
    }
    bool fits = value && fields->fields_length + pair_length <= SC2_FIELDS_CAPACITY;
    if (fits) {
        snprintf(fields->fields + fields->fields_length, pair_length, "%s=%s", name, value);
        fields->fields_length += pair_length;
    }
    sequence_write_step(&fields->sequence);
    return !value || fits;
}

const char *sc2_inbox_take(sc2_fields *fields, uint32_t *length) {
    uint32_t taken = atomic_load_explicit(atomic_word(&fields->inbox_length), memory_order_acquire);
    if (!taken)
        return nullptr;
    if (taken > SC2_INBOX_CAPACITY)
        taken = SC2_INBOX_CAPACITY;
    memcpy(inbox_copy, fields->inbox, taken);
    inbox_copy[taken] = 0;
    atomic_store_explicit(atomic_word(&fields->inbox_length), 0, memory_order_release);
    futex_wake(&fields->inbox_length);
    *length = taken;
    return inbox_copy;
}

// Every process and its parent, from /proc/*/stat. The caller frees.
static Process *process_list(size_t *count) {
    Process *processes = nullptr;
    size_t   capacity = 0;
    *count = 0;
    DIR *directory = opendir("/proc");
    for (struct dirent *entry; directory && (entry = readdir(directory));) {
        int32_t pid = atoi(entry->d_name);
        char    path[64], stat[512];
        snprintf(path, sizeof path, "/proc/%d/stat", pid);
        int file = pid > 0 ? open(path, O_RDONLY | O_CLOEXEC) : -1;
        if (file < 0)
            continue;
        ssize_t length = read(file, stat, sizeof stat - 1);
        close(file);
        stat[length > 0 ? length : 0] = 0;
        char   *after_name = strrchr(stat, ')');  // the name may hold spaces and parentheses
        int32_t parent;
        if (!after_name || sscanf(after_name, ") %*c %d", &parent) != 1)
            continue;
        if (*count == capacity) {
            capacity = capacity ? capacity * 2 : 256;
            Process *grown = realloc(processes, capacity * sizeof *grown);
            if (!grown)
                break;
            processes = grown;
        }
        processes[(*count)++] = (Process){pid, parent};
    }
    if (directory)
        closedir(directory);
    return processes;
}

// Maps the sc2-fields memfd pid holds open, or 0.
static sc2_fields *fields_map(int32_t pid) {
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/fd", pid);
    DIR        *directory = opendir(path);
    sc2_fields *fields = nullptr;
    for (struct dirent *entry; directory && !fields && (entry = readdir(directory));) {
        char link[96], target[64];
        snprintf(link, sizeof link, "%s/%s", path, entry->d_name);
        ssize_t length = readlink(link, target, sizeof target - 1);
        if (length < 0)
            continue;
        target[length] = 0;
        if (strcmp(target, "/memfd:sc2-fields (deleted)") != 0)
            continue;
        int         memory_file = open(link, O_RDWR | O_CLOEXEC);
        struct stat status;
        if (memory_file < 0)
            continue;
        void *address = MAP_FAILED;
        if (fstat(memory_file, &status) == 0 && status.st_size >= (off_t)sizeof *fields)
            address = mmap(nullptr, sizeof *fields, PROT_READ | PROT_WRITE, MAP_SHARED, memory_file, 0);
        close(memory_file);
        if (address == MAP_FAILED)
            continue;
        fields = address;
        if (fields->magic != SC2_FIELDS_MAGIC || fields->version != SC2_FIELDS_VERSION) {
            munmap(address, sizeof *fields);
            fields = nullptr;
        }
    }
    if (directory)
        closedir(directory);
    return fields;
}

// Searches breadth first from pid, so the nearest holder wins and a wrapper that did not exec still works.
sc2_fields *sc2_fields_attach(int32_t pid) {
    if (pid <= 0)
        return nullptr;
    sc2_fields *fields = fields_map(pid);
    if (fields)
        return fields;
    size_t   count;
    Process *processes = process_list(&count);
    int32_t *tree = malloc((count + 1) * sizeof *tree);
    size_t   tree_count = 0;
    if (tree)
        tree[tree_count++] = pid;
    for (size_t index = 0; index < tree_count && !fields; index++)
        for (size_t other = 0; other < count && tree_count <= count && !fields; other++)
            if (processes[other].parent == tree[index]) {
                tree[tree_count++] = processes[other].pid;
                fields = fields_map(processes[other].pid);
            }
    free(tree);
    free(processes);
    return fields;
}

// Finds the pair in the shared memory and copies it alone. Until the sequence shows no write came
// between, both may be torn, so every read stays within length.
const char *sc2_fields_get(sc2_fields *fields, const char *name) {
    for (int tries = 0; tries < READ_TRIES; tries++) {
        uint32_t begun = atomic_load_explicit(atomic_word(&fields->sequence), memory_order_acquire);
        uint32_t length = atomic_load_explicit(atomic_word(&fields->fields_length), memory_order_relaxed);
        if (length > SC2_FIELDS_CAPACITY)
            length = SC2_FIELDS_CAPACITY;
        char *pair = pair_find(fields->fields, length, name);
        if (pair) {
            size_t pair_length = strnlen(pair, fields->fields + length - pair);
            memcpy(fields_copy, pair, pair_length);
            fields_copy[pair_length] = 0;
        }
        atomic_thread_fence(memory_order_acquire);
        if (begun % 2 == 0 && atomic_load_explicit(atomic_word(&fields->sequence), memory_order_relaxed) == begun)
            return pair ? fields_copy + strlen(name) + 1 : nullptr;
        sched_yield();
    }
    return nullptr;
}

int sc2_inbox_put(sc2_fields *fields, const char *line, const char *feed, uint32_t feed_length) {
    size_t line_length = strlen(line);
    if (line_length + 1 + (size_t)feed_length > SC2_INBOX_CAPACITY)
        return SC2_INBOX_TOO_BIG;
    if (atomic_load_explicit(atomic_word(&fields->inbox_length), memory_order_acquire))
        return SC2_INBOX_BUSY;
    memcpy(fields->inbox, line, line_length + 1);
    if (feed_length)
        memcpy(fields->inbox + line_length + 1, feed, feed_length);
    atomic_store_explicit(atomic_word(&fields->inbox_length), (uint32_t)(line_length + 1 + feed_length),
                          memory_order_release);
    futex_wake(&fields->inbox_length);
    return SC2_INBOX_SENT;
}

void sc2_fields_detach(sc2_fields *fields) {
    if (fields)
        munmap(fields, sizeof *fields);
}
