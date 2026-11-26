#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <wayland-client.h>

#include "display.h"
#include "wlr-output-management-unstable-v1-client-protocol.h"

static_assert(sizeof(display_head) == 1768, "display.odin's Display_Head mirrors it");

struct mode {
    struct zwlr_output_mode_v1 *object;
    display_mode                shown;
    bool                        gone;  // finished; dropped at the next done
};

struct head {
    struct display             *display;
    struct zwlr_output_head_v1 *object;
    display_head                shown;  // its modes and mode are filled at the take
    struct mode               **modes;
    size_t                      mode_count;
    struct mode                *current;
    struct head                *next;
};

struct display {
    struct wl_display             *wayland;
    struct zwlr_output_manager_v1 *manager;
    struct head                   *heads;
    uint32_t                       serial;
    bool                           changed;
    bool                           ended;  // an apply's outcome waits to be taken
    display_outcome                outcome;
    pthread_mutex_t                lock;  // all but wayland: the waiting thread writes, the frame reads
};

static void text_put(char *field, size_t size, const char *text) {
    snprintf(field, size, "%s", text);
}

static void mode_size(void *data, struct zwlr_output_mode_v1 *object, int32_t width, int32_t height) {
    (void)object;
    struct mode *mode = data;
    mode->shown.width = width, mode->shown.height = height;
}

static void mode_refresh(void *data, struct zwlr_output_mode_v1 *object, int32_t refresh) {
    (void)object;
    ((struct mode *)data)->shown.refresh = refresh;
}

static void mode_preferred(void *data, struct zwlr_output_mode_v1 *object) {
    (void)object;
    ((struct mode *)data)->shown.preferred = true;
}

static void mode_finished(void *data, struct zwlr_output_mode_v1 *object) {
    (void)object;
    ((struct mode *)data)->gone = true;
}

static const struct zwlr_output_mode_v1_listener mode_listener = {
    .size = mode_size,
    .refresh = mode_refresh,
    .preferred = mode_preferred,
    .finished = mode_finished,
};

static void head_name(void *data, struct zwlr_output_head_v1 *object, const char *name) {
    (void)object;
    struct head *head = data;
    text_put(head->shown.name, sizeof head->shown.name, name);
}

static void head_description(void *data, struct zwlr_output_head_v1 *object, const char *description) {
    (void)object;
    struct head *head = data;
    text_put(head->shown.description, sizeof head->shown.description, description);
}

static void head_physical_size(void *data, struct zwlr_output_head_v1 *object, int32_t width, int32_t height) {
    (void)data, (void)object, (void)width, (void)height;
}

static void head_mode(void *data, struct zwlr_output_head_v1 *object, struct zwlr_output_mode_v1 *mode_object) {
    (void)object;
    struct head  *head = data;
    struct mode **modes = realloc(head->modes, (head->mode_count + 1) * sizeof *modes);
    if (modes)
        head->modes = modes;
    struct mode *mode = modes ? calloc(1, sizeof *mode) : nullptr;
    if (!mode) {
        zwlr_output_mode_v1_destroy(mode_object);
        return;
    }
    mode->object = mode_object;
    head->modes[head->mode_count++] = mode;
    zwlr_output_mode_v1_add_listener(mode_object, &mode_listener, mode);
}

static void head_enabled(void *data, struct zwlr_output_head_v1 *object, int32_t enabled) {
    (void)object;
    ((struct head *)data)->shown.enabled = enabled;
}

static void head_current_mode(void *data, struct zwlr_output_head_v1 *object, struct zwlr_output_mode_v1 *mode_object) {
    (void)object;
    struct head *head = data;
    for (size_t index = 0; index < head->mode_count; index++)
        if (head->modes[index]->object == mode_object)
            head->current = head->modes[index];
}

static void head_position(void *data, struct zwlr_output_head_v1 *object, int32_t x, int32_t y) {
    (void)object;
    struct head *head = data;
    head->shown.x = x, head->shown.y = y;
}

static void head_transform(void *data, struct zwlr_output_head_v1 *object, int32_t transform) {
    (void)object;
    ((struct head *)data)->shown.transform = transform;
}

static void head_scale(void *data, struct zwlr_output_head_v1 *object, wl_fixed_t scale) {
    (void)object;
    ((struct head *)data)->shown.scale = wl_fixed_to_double(scale);
}

static void head_free(struct head *head) {
    for (size_t index = 0; index < head->mode_count; index++) {
        zwlr_output_mode_v1_destroy(head->modes[index]->object);
        free(head->modes[index]);
    }
    free(head->modes);
    zwlr_output_head_v1_destroy(head->object);
    free(head);
}

static void head_finished(void *data, struct zwlr_output_head_v1 *object) {
    (void)object;
    struct head  *head = data;
    struct head **link = &head->display->heads;
    while (*link != head)
        link = &(*link)->next;
    *link = head->next;
    head_free(head);
}

static const struct zwlr_output_head_v1_listener head_listener = {
    .name = head_name,
    .description = head_description,
    .physical_size = head_physical_size,
    .mode = head_mode,
    .enabled = head_enabled,
    .current_mode = head_current_mode,
    .position = head_position,
    .transform = head_transform,
    .scale = head_scale,
    .finished = head_finished,
};

static void manager_head(void *data, struct zwlr_output_manager_v1 *object, struct zwlr_output_head_v1 *head_object) {
    (void)object;
    struct display *display = data;
    struct head    *head = calloc(1, sizeof *head);
    if (!head) {
        zwlr_output_head_v1_destroy(head_object);
        return;
    }
    head->display = display, head->object = head_object, head->shown.scale = 1;
    head->next = display->heads;
    display->heads = head;
    zwlr_output_head_v1_add_listener(head_object, &head_listener, head);
}

// Drops the finished modes, which the compositor sends before the done.
static void modes_compact(struct head *head) {
    size_t kept = 0;
    for (size_t index = 0; index < head->mode_count; index++) {
        struct mode *mode = head->modes[index];
        if (!mode->gone) {
            head->modes[kept++] = mode;
            continue;
        }
        if (head->current == mode)
            head->current = nullptr;
        zwlr_output_mode_v1_destroy(mode->object);
        free(mode);
    }
    head->mode_count = kept;
}

static void manager_done(void *data, struct zwlr_output_manager_v1 *object, uint32_t serial) {
    (void)object;
    struct display *display = data;
    for (struct head *head = display->heads; head; head = head->next)
        modes_compact(head);
    display->serial = serial;
    display->changed = true;
}

static void manager_finished(void *data, struct zwlr_output_manager_v1 *object) {
    (void)data, (void)object;
}

static const struct zwlr_output_manager_v1_listener manager_listener = {
    .head = manager_head,
    .done = manager_done,
    .finished = manager_finished,
};

static void registry_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    (void)version;
    struct display *display = data;
    if (strcmp(interface, zwlr_output_manager_v1_interface.name) != 0)
        return;
    // its listener before the roundtrip ends, which brings the first heads
    display->manager = wl_registry_bind(registry, name, &zwlr_output_manager_v1_interface, 1);
    zwlr_output_manager_v1_add_listener(display->manager, &manager_listener, display);
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data, (void)registry, (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_global_remove,
};

display *display_open(void) {
    display *opened = calloc(1, sizeof *opened);
    if (!opened)
        return nullptr;
    pthread_mutex_init(&opened->lock, nullptr);
    opened->wayland = wl_display_connect(nullptr);
    if (!opened->wayland) {
        free(opened);
        return nullptr;
    }
    struct wl_registry *registry = wl_display_get_registry(opened->wayland);
    wl_registry_add_listener(registry, &registry_listener, opened);
    wl_display_roundtrip(opened->wayland);
    wl_registry_destroy(registry);
    if (!opened->manager) {
        wl_display_disconnect(opened->wayland);
        free(opened);
        return nullptr;
    }
    wl_display_roundtrip(opened->wayland);
    return opened;
}

bool display_wait(display *display) {
    while (wl_display_prepare_read(display->wayland) != 0) {
        pthread_mutex_lock(&display->lock);
        wl_display_dispatch_pending(display->wayland);
        pthread_mutex_unlock(&display->lock);
    }
    wl_display_flush(display->wayland);
    struct pollfd waiting = {.fd = wl_display_get_fd(display->wayland), .events = POLLIN};
    if (poll(&waiting, 1, -1) < 0) {
        wl_display_cancel_read(display->wayland);
        return true;
    }
    if (wl_display_read_events(display->wayland) < 0)
        return false;
    pthread_mutex_lock(&display->lock);
    int dispatched = wl_display_dispatch_pending(display->wayland);
    pthread_mutex_unlock(&display->lock);
    return dispatched >= 0;
}

bool display_changed(display *display) {
    pthread_mutex_lock(&display->lock);
    bool changed = display->changed;
    display->changed = false;
    pthread_mutex_unlock(&display->lock);
    return changed;
}

size_t display_heads_take(display *display, display_head *heads, size_t capacity) {
    pthread_mutex_lock(&display->lock);
    size_t count = 0;
    for (struct head *head = display->heads; head && count < capacity; head = head->next) {
        display_head *taken = &heads[count++];
        *taken = head->shown;
        taken->mode_count = 0;
        for (size_t index = 0; index < head->mode_count && index < DISPLAY_MODES; index++) {
            if (head->modes[index] == head->current)
                taken->mode = taken->mode_count;
            taken->modes[taken->mode_count++] = head->modes[index]->shown;
        }
    }
    pthread_mutex_unlock(&display->lock);
    return count;
}

static void configuration_end(struct display *display, struct zwlr_output_configuration_v1 *configuration, display_outcome outcome) {
    display->outcome = outcome;
    display->ended = true;
    zwlr_output_configuration_v1_destroy(configuration);
}

static void configuration_succeeded(void *data, struct zwlr_output_configuration_v1 *configuration) {
    configuration_end(data, configuration, DISPLAY_APPLIED);
}

static void configuration_failed(void *data, struct zwlr_output_configuration_v1 *configuration) {
    configuration_end(data, configuration, DISPLAY_FAILED);
}

static void configuration_cancelled(void *data, struct zwlr_output_configuration_v1 *configuration) {
    configuration_end(data, configuration, DISPLAY_CANCELLED);
}

static const struct zwlr_output_configuration_v1_listener configuration_listener = {
    .succeeded = configuration_succeeded,
    .failed = configuration_failed,
    .cancelled = configuration_cancelled,
};

// The protocol wants every head enabled or disabled in a configuration. With no mode the head
// keeps the one it has.
static void head_configure(struct zwlr_output_configuration_v1 *configuration, struct head *head, const display_head *wanted, struct mode *mode) {
    if (!wanted->enabled) {
        zwlr_output_configuration_v1_disable_head(configuration, head->object);
        return;
    }
    struct zwlr_output_configuration_head_v1 *configured = zwlr_output_configuration_v1_enable_head(configuration, head->object);
    if (mode)
        zwlr_output_configuration_head_v1_set_mode(configured, mode->object);
    zwlr_output_configuration_head_v1_set_position(configured, wanted->x, wanted->y);
    zwlr_output_configuration_head_v1_set_transform(configured, wanted->transform);
    zwlr_output_configuration_head_v1_set_scale(configured, wl_fixed_from_double(wanted->scale));
}

void display_apply(display *display, const display_head *heads, size_t count) {
    pthread_mutex_lock(&display->lock);
    struct zwlr_output_configuration_v1 *configuration = zwlr_output_manager_v1_create_configuration(display->manager, display->serial);
    zwlr_output_configuration_v1_add_listener(configuration, &configuration_listener, display);
    for (struct head *head = display->heads; head; head = head->next) {
        const display_head *wanted = nullptr;
        for (size_t index = 0; index < count && !wanted; index++)
            if (strcmp(heads[index].name, head->shown.name) == 0)
                wanted = &heads[index];
        if (!wanted)
            head_configure(configuration, head, &head->shown, head->current);
        else if (wanted->mode >= 0 && (size_t)wanted->mode < head->mode_count)
            head_configure(configuration, head, wanted, head->modes[wanted->mode]);
        else
            head_configure(configuration, head, wanted, nullptr);
    }
    zwlr_output_configuration_v1_apply(configuration);
    wl_display_flush(display->wayland);
    pthread_mutex_unlock(&display->lock);
}

bool display_outcome_take(display *display, display_outcome *outcome) {
    pthread_mutex_lock(&display->lock);
    bool ended = display->ended;
    *outcome = display->outcome;
    display->ended = false;
    pthread_mutex_unlock(&display->lock);
    return ended;
}
