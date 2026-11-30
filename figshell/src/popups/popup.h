// What figshell's popups share: an sc2 popup in the host's look, closed when it loses the
// keyboard, inside a round border; kippsrv's facts; keys and clicks. the bar starts each one as
//     sc2 figshell-NAME SOCKET [ARGUMENT]
#ifndef POPUP_H
#define POPUP_H

#include <stdint.h>

#include "kipp.h"
#include "sc2.h"

enum { POPUP_FACT_CAPACITY = 512 };

// Evdev scancodes; Escape, Return, BackSpace and Delete come as text.
enum { SCANCODE_UP = 103, SCANCODE_DOWN = 108, SCANCODE_LEFT = 105, SCANCODE_RIGHT = 106 };
enum { CODEPOINT_BACKSPACE = 0x08, CODEPOINT_RETURN = 0x0d, CODEPOINT_ESCAPE = 0x1b, CODEPOINT_DELETE = 0x7f };

// From the palette, each tick: base01 behind everything, as base16 has for popups.
enum { STYLE_TEXT, STYLE_DIM, STYLE_HEAD, STYLE_SELECTED, STYLE_URGENT, STYLE_TROUGH };

typedef struct popup {
    sc2_screen         *screen;
    struct kipp_client *kipp;                          // NULL when the popup reads no facts
    struct kipp_message facts[POPUP_FACT_CAPACITY];   // retained, by topic
    int                 fact_count;
    int                 columns, rows;                // inside the border
    uint32_t            text_read;
    uint8_t             keys_seen[512];
    uint8_t             clicks_seen;
} popup;

// Opens the screen, and reads the facts each pattern matches from kippsrv at argv[1]
// until it has sent them all. 0 when no host runs it, or kippsrv cannot be reached.
int  popup_open(popup *popup, int argc, char **argv, const char *const *patterns, int pattern_count);
// Where it shows and its size inside the border; before the first tick.
void popup_place(popup *popup, uint8_t position, int columns, int rows);
// Commits, then takes kippsrv's changes and clears the cells; 0 once the host closed it.
int  popup_tick(popup *popup);
// The window closes with the popup; any other end goes back to sc2's prompt.
void popup_close(popup *popup);

const struct kipp_message *popup_fact(const popup *popup, const char *topic);
const char *popup_field(const struct kipp_message *fact, const char *key);  // "" when it has none
void popup_publish(popup *popup, const char *topic, ...);  // key, value pairs, then NULL

int  popup_typed(popup *popup, uint32_t *codepoint);       // 1 with the next codepoint typed
int  popup_pressed(popup *popup, int scancode);            // whether the key went down since the last tick
int  popup_clicked(popup *popup, int *column, int *row);   // 1 when the left button went down inside

// Text from column, row inside the border, cut at its edge; the column after it.
int  popup_put(popup *popup, int column, int row, const char *text, uint32_t style);
void popup_fill(popup *popup, int column, int row, int width, uint32_t codepoint, uint32_t style);
int  popup_text_width(const char *text);                   // in cells, one a codepoint

void popup_run(const char *command);                       // through sh, detached

#endif
