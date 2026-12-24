// A lock client that shows nothing: locks the session, and unlocks it on SIGTERM.
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <wayland-client.h>
#include "ext-session-lock-v1.h"

static struct ext_session_lock_manager_v1 *manager;
static volatile sig_atomic_t ending;

static void end(int number) { (void)number; ending = 1; }

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    (void)data, (void)version;
    if (strcmp(interface, ext_session_lock_manager_v1_interface.name) == 0)
        manager = wl_registry_bind(registry, name, &ext_session_lock_manager_v1_interface, 1);
}
static void global_remove(void *data, struct wl_registry *registry, uint32_t name) { (void)data, (void)registry, (void)name; }
static void locked(void *data, struct ext_session_lock_v1 *lock) { (void)lock; *(int *)data = 1; }
static void finished(void *data, struct ext_session_lock_v1 *lock) { (void)data, (void)lock; }

int main(void) {
    static const struct wl_registry_listener registry_listener = {global, global_remove};
    static const struct ext_session_lock_v1_listener lock_listener = {locked, finished};
    int is_locked = 0;
    sigset_t held, open;
    struct wl_display *display = wl_display_connect(NULL);
    if (!display)
        return 1;
    wl_registry_add_listener(wl_display_get_registry(display), &registry_listener, NULL);
    wl_display_roundtrip(display);
    if (!manager)
        return 1;

    sigemptyset(&held);
    sigaddset(&held, SIGTERM);
    sigprocmask(SIG_BLOCK, &held, &open);
    signal(SIGTERM, end);
    struct ext_session_lock_v1 *lock = ext_session_lock_manager_v1_lock(manager);
    ext_session_lock_v1_add_listener(lock, &lock_listener, &is_locked);
    wl_display_roundtrip(display);
    if (!is_locked)
        return 1;
    while (!ending)
        sigsuspend(&open);
    ext_session_lock_v1_unlock_and_destroy(lock);
    return wl_display_roundtrip(display) < 0;
}
