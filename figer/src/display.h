// figer's display: the compositor's monitors through wlr-output-management, spoken here so the
// user needs no tool for it. figer/ws.md decision 16. One thread waits for the compositor's events;
// the frame takes the heads and applies a whole layout.
#ifndef DISPLAY_H
#define DISPLAY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct display display;

enum {
    DISPLAY_NAME = 64,
    DISPLAY_DESCRIPTION = 128,
    DISPLAY_MODES = 96,  // a head's modes past these are not taken
};

typedef struct {
    int32_t width, height;
    int32_t refresh;  // mHz; 0 when the compositor gives none
    bool    preferred;
} display_mode;

// One monitor. A head given to display_apply is one display_heads_take gave, edited.
typedef struct {
    char         name[DISPLAY_NAME];  // the connector: "DP-1"
    char         description[DISPLAY_DESCRIPTION];
    bool         enabled;
    int32_t      mode;       // the current one's index in modes, while enabled
    int32_t      x, y;
    int32_t      transform;  // wl_output_transform
    double       scale;
    display_mode modes[DISPLAY_MODES];
    int32_t      mode_count;
} display_head;

typedef enum {
    DISPLAY_APPLIED,
    DISPLAY_FAILED,     // the compositor refused the layout
    DISPLAY_CANCELLED,  // the heads changed before it came; take them again
} display_outcome;

// Connects to $WAYLAND_DISPLAY and reads the heads; 0 when there is no compositor or it lacks
// wlr-output-management.
display *display_open(void);
// Blocks until the compositor sends, and takes it; false once the connection is gone.
bool     display_wait(display *display);
// True once after each change to the heads.
bool     display_changed(display *display);
// The heads as they stand, up to capacity; gives the count.
size_t   display_heads_take(display *display, display_head *heads, size_t capacity);
// Sends the layout. A head not in heads, as one that came after the take, is kept as it is.
void     display_apply(display *display, const display_head *heads, size_t count);
// True once when an apply has ended, with how.
bool     display_outcome_take(display *display, display_outcome *outcome);

#endif
