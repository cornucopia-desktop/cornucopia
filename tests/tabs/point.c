// A virtual pointer: moves to x, y on a width by height desktop, then clicks, right-clicks, turns
// the wheel a notch down, or drags. Usage: point WIDTH HEIGHT X Y [click|right|wheel|drag|right-drag TOX TOY]
#define _POSIX_C_SOURCE 200809L // clock_gettime
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>

#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"

static struct zwlr_virtual_pointer_manager_v1 *manager;

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    if (strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name) == 0)
        manager = wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {
}

// events carry the time, so two clicks from two runs are as far apart as the runs were
static uint32_t now(void) {
    struct timespec clock;
    clock_gettime(CLOCK_MONOTONIC, &clock);
    return (uint32_t)(clock.tv_sec * 1000 + clock.tv_nsec / 1000000);
}

static const struct wl_registry_listener registry_listener = {global, global_remove};

int main(int count, char **arguments) {
    if (count < 5) {
        fprintf(stderr, "usage: point WIDTH HEIGHT X Y [click|right|wheel|drag|right-drag TOX TOY]\n");
        return 2;
    }
    struct wl_display *display = wl_display_connect(NULL);
    if (!display)
        return 1;
    wl_registry_add_listener(wl_display_get_registry(display), &registry_listener, NULL);
    wl_display_roundtrip(display);
    if (!manager)
        return 1;
    struct zwlr_virtual_pointer_v1 *pointer = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, NULL);
    zwlr_virtual_pointer_v1_motion_absolute(pointer, now(), atoi(arguments[3]), atoi(arguments[4]), atoi(arguments[1]),
                                            atoi(arguments[2]));
    zwlr_virtual_pointer_v1_frame(pointer);
    if (count > 5 && strcmp(arguments[5], "click") == 0) {
        zwlr_virtual_pointer_v1_button(pointer, now(), BTN_LEFT, WL_POINTER_BUTTON_STATE_PRESSED);
        zwlr_virtual_pointer_v1_frame(pointer);
        zwlr_virtual_pointer_v1_button(pointer, now(), BTN_LEFT, WL_POINTER_BUTTON_STATE_RELEASED);
        zwlr_virtual_pointer_v1_frame(pointer);
    } else if (count > 5 && strcmp(arguments[5], "right") == 0) {
        zwlr_virtual_pointer_v1_button(pointer, now(), BTN_RIGHT, WL_POINTER_BUTTON_STATE_PRESSED);
        zwlr_virtual_pointer_v1_frame(pointer);
        zwlr_virtual_pointer_v1_button(pointer, now(), BTN_RIGHT, WL_POINTER_BUTTON_STATE_RELEASED);
        zwlr_virtual_pointer_v1_frame(pointer);
    } else if (count > 7 && (strcmp(arguments[5], "drag") == 0 || strcmp(arguments[5], "right-drag") == 0)) {
        /* one pointer throughout: one destroyed with its button down lets the button go */
        unsigned int button = strcmp(arguments[5], "drag") == 0 ? BTN_LEFT : BTN_RIGHT;
        zwlr_virtual_pointer_v1_button(pointer, now(), button, WL_POINTER_BUTTON_STATE_PRESSED);
        zwlr_virtual_pointer_v1_frame(pointer);
        wl_display_roundtrip(display);
        // in steps, as a hand moves: a toolkit starts its drag only past a threshold, and that takes a moment
        int fromx = atoi(arguments[3]), fromy = atoi(arguments[4]), tox = atoi(arguments[6]), toy = atoi(arguments[7]);
        for (int step = 1; step <= 20; step++) {
            zwlr_virtual_pointer_v1_motion_absolute(pointer, now(), fromx + (tox - fromx) * step / 20,
                                                    fromy + (toy - fromy) * step / 20, atoi(arguments[1]), atoi(arguments[2]));
            zwlr_virtual_pointer_v1_frame(pointer);
            wl_display_roundtrip(display);
            nanosleep(&(struct timespec){.tv_nsec = 20000000}, NULL);
        }
        zwlr_virtual_pointer_v1_button(pointer, now(), button, WL_POINTER_BUTTON_STATE_RELEASED);
        zwlr_virtual_pointer_v1_frame(pointer);
    } else if (count > 5 && strcmp(arguments[5], "wheel") == 0) {
        zwlr_virtual_pointer_v1_axis_source(pointer, WL_POINTER_AXIS_SOURCE_WHEEL);
        zwlr_virtual_pointer_v1_axis_discrete(pointer, now(), WL_POINTER_AXIS_VERTICAL_SCROLL, wl_fixed_from_int(15), 1);
        zwlr_virtual_pointer_v1_frame(pointer);
    }
    wl_display_roundtrip(display);
    zwlr_virtual_pointer_v1_destroy(pointer);
    wl_display_roundtrip(display);
    wl_display_disconnect(display);
    return 0;
}
