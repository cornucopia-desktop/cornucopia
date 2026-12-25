// A virtual pointer that moves as a hand does, and a US keyboard. Reads one command a line from stdin, answers "ok"
// to each: move X Y MILLISECONDS | down | up | wheel NOTCHES | chord Super_L+shift+Return | type MILLISECONDS TEXT.
// Keys go out on their real scancodes, which sc2 apps read; wtype numbers its own from 1, Escape's.
// Usage: hand WIDTH HEIGHT
#define _GNU_SOURCE // memfd_create
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1-client-protocol.h"
#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"

enum { STEP_MS = 8, KEY_HELD_MS = 30, XKB_OFFSET = 8, CHORD_LIMIT = 5 };

static struct zwlr_virtual_pointer_manager_v1 *manager;
static struct zwp_virtual_keyboard_manager_v1 *keyboard_manager;
static struct zwp_virtual_keyboard_v1 *keyboard;
static struct xkb_keymap *keymap;
static struct xkb_state *keys;
static struct wl_seat *seat;
static struct wl_display *display;
static struct zwlr_virtual_pointer_v1 *pointer;
static double x, y;
static int width, height;

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    if (strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name) == 0)
        manager = wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
    else if (strcmp(interface, zwp_virtual_keyboard_manager_v1_interface.name) == 0)
        keyboard_manager = wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
    else if (strcmp(interface, wl_seat_interface.name) == 0)
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {
}

static const struct wl_registry_listener registry_listener = {global, global_remove};

static uint32_t now(void) {
    struct timespec clock;
    clock_gettime(CLOCK_MONOTONIC, &clock);
    return (uint32_t)(clock.tv_sec * 1000 + clock.tv_nsec / 1000000);
}

static void rest(int milliseconds) {
    nanosleep(&(struct timespec){milliseconds / 1000, milliseconds % 1000 * 1000000L}, NULL);
}

static void send_frame(void) {
    zwlr_virtual_pointer_v1_frame(pointer);
    wl_display_roundtrip(display);
}

static void place(double to_x, double to_y) {
    x = to_x;
    y = to_y;
    // in sixteenths of a pixel, so slow ends of a move do not jump
    zwlr_virtual_pointer_v1_motion_absolute(pointer, now(), (uint32_t)(x * 16), (uint32_t)(y * 16), width * 16, height * 16);
    send_frame();
}

// minimum jerk: starts and ends at rest
static double ease(double t) {
    return t * t * t * (10 + t * (6 * t - 15));
}

static void move(double to_x, double to_y, int milliseconds) {
    double from_x = x, from_y = y;
    uint32_t start = now();
    for (uint32_t passed = 0; passed < (uint32_t)milliseconds; passed = now() - start) {
        double share = ease((double)passed / milliseconds);
        place(from_x + (to_x - from_x) * share, from_y + (to_y - from_y) * share);
        rest(STEP_MS);
    }
    place(to_x, to_y);
}

static void button(uint32_t state) {
    zwlr_virtual_pointer_v1_button(pointer, now(), BTN_LEFT, state);
    send_frame();
}

static void wheel(int notches) {
    zwlr_virtual_pointer_v1_axis_source(pointer, WL_POINTER_AXIS_SOURCE_WHEEL);
    zwlr_virtual_pointer_v1_axis_discrete(pointer, now(), WL_POINTER_AXIS_VERTICAL_SCROLL, wl_fixed_from_int(15 * notches), notches);
    send_frame();
}

static void keyboard_open(void) {
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    keymap = xkb_keymap_new_from_names(context, &(struct xkb_rule_names){.layout = "us"}, XKB_KEYMAP_COMPILE_NO_FLAGS);
    keys = xkb_state_new(keymap);
    char *text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    size_t size = strlen(text) + 1;
    int file = memfd_create("keymap", MFD_CLOEXEC);
    if (write(file, text, size) != (ssize_t)size)
        exit(1);
    keyboard = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(keyboard_manager, seat);
    zwp_virtual_keyboard_v1_keymap(keyboard, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, file, size);
    free(text);
}

static void key(xkb_keycode_t code, bool down) {
    zwp_virtual_keyboard_v1_key(keyboard, now(), code - XKB_OFFSET, down);
    xkb_state_update_key(keys, code, down ? XKB_KEY_DOWN : XKB_KEY_UP);
    zwp_virtual_keyboard_v1_modifiers(keyboard, xkb_state_serialize_mods(keys, XKB_STATE_MODS_DEPRESSED), 0, 0, 0);
    wl_display_roundtrip(display);
}

// The key that gives symbol, 0 when none does; shifted when it needs shift.
static xkb_keycode_t key_find(xkb_keysym_t symbol, bool *shifted) {
    for (xkb_level_index_t level = 0; level < 2; level++) {
        for (xkb_keycode_t code = xkb_keymap_min_keycode(keymap); code <= xkb_keymap_max_keycode(keymap); code++) {
            const xkb_keysym_t *symbols;
            if (xkb_keymap_key_get_syms_by_level(keymap, code, 0, level, &symbols) == 1 && symbols[0] == symbol) {
                *shifted = level == 1;
                return code;
            }
        }
    }
    return 0;
}

static bool chord(char *names) {
    xkb_keycode_t held[CHORD_LIMIT];
    int count = 0;
    bool shifted;
    for (char *name = strtok(names, "+\n"); name; name = strtok(NULL, "+\n")) {
        if (count == CHORD_LIMIT || !(held[count] = key_find(xkb_keysym_from_name(name, XKB_KEYSYM_NO_FLAGS), &shifted)))
            return false;
        key(held[count++], true);
    }
    rest(KEY_HELD_MS);
    while (count > 0)
        key(held[--count], false);
    return true;
}

static bool type(const char *text, int milliseconds) {
    bool shifted;
    xkb_keycode_t shift = key_find(XKB_KEY_Shift_L, &shifted);
    for (; *text && *text != '\n'; text++) {
        xkb_keycode_t code = key_find(xkb_utf32_to_keysym((unsigned char)*text), &shifted);
        if (!code)
            return false;
        if (shifted)
            key(shift, true);
        key(code, true);
        rest(KEY_HELD_MS);
        key(code, false);
        if (shifted)
            key(shift, false);
        rest(milliseconds);
    }
    return true;
}

int main(int count, char **arguments) {
    if (count != 3) {
        fprintf(stderr, "usage: hand WIDTH HEIGHT\n");
        return 2;
    }
    width = atoi(arguments[1]);
    height = atoi(arguments[2]);
    display = wl_display_connect(NULL);
    if (!display)
        return 1;
    wl_registry_add_listener(wl_display_get_registry(display), &registry_listener, NULL);
    wl_display_roundtrip(display);
    if (!manager || !keyboard_manager || !seat)
        return 1;
    pointer = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, NULL);
    place(width / 2, height / 2);
    keyboard_open();

    char line[512];
    double to_x, to_y;
    int amount, start;
    while (fgets(line, sizeof line, stdin)) {
        if (sscanf(line, "move %lf %lf %d", &to_x, &to_y, &amount) == 3)
            move(to_x, to_y, amount);
        else if (strcmp(line, "down\n") == 0)
            button(WL_POINTER_BUTTON_STATE_PRESSED);
        else if (strcmp(line, "up\n") == 0)
            button(WL_POINTER_BUTTON_STATE_RELEASED);
        else if (sscanf(line, "wheel %d", &amount) == 1)
            wheel(amount);
        else if (strncmp(line, "chord ", 6) == 0 && chord(line + 6))
            ;
        else if (sscanf(line, "type %d%n", &amount, &start) == 1 && type(line + start + 1, amount))
            ;
        else {
            fprintf(stderr, "hand: unknown command: %s", line);
            return 2;
        }
        puts("ok");
        fflush(stdout);
    }
    return 0;
}
