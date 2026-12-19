// A shell on a pty, read by libghostty-vt, for figer and pearuser. One thread waits for the
// shell's output; the frame sends keys and takes the cells. figer/ws.md decision 7.
#ifndef TERMINAL_H
#define TERMINAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct terminal terminal;

enum {
    TERMINAL_OWN_FOREGROUND = 1 << 0,  // else the theme's text color
    TERMINAL_OWN_BACKGROUND = 1 << 1,  // else the theme's background
    TERMINAL_WIDE = 1 << 2,            // two columns; the next cell is its spacer
    TERMINAL_SPACER = 1 << 3,          // the second column of a wide cell: draw nothing
    TERMINAL_BOLD = 1 << 4,
    TERMINAL_ITALIC = 1 << 5,
    TERMINAL_UNDERLINE = 1 << 6,
    TERMINAL_SELECTED = 1 << 7,
};

typedef struct {
    uint32_t codepoint;  // the first of its grapheme; 0 in a cell with no text
    uint32_t foreground, background;  // 0xRRGGBBAA, inverse already applied
    uint32_t flags;
} terminal_cell;

typedef struct {
    terminal_cell *cells;  // columns × rows, row by row; the caller's
    uint16_t       cursor_column, cursor_row;
    bool           cursor_shown;
} terminal_view;

// Starts $SHELL, else /bin/sh, in folder on a pty of this size; 0 when it cannot.
terminal *terminal_open(uint16_t columns, uint16_t rows, const char *folder);
// Blocks until the shell writes, and feeds it to the vt; false once the shell has ended. After
// terminal_close, the false is the waiting thread's last touch, and it frees the terminal.
bool      terminal_wait(terminal *terminal);
// Hangs up the shell. The caller lets go of terminal; it is freed once its thread is done too.
void      terminal_close(terminal *terminal);
void      terminal_send(terminal *terminal, const char *bytes, size_t length);
// bytes on the screen as if the shell wrote them, in place of the prompt's line; the shell is then
// asked, as on a resize, to draw its prompt again below. For a shell at its prompt, not a job.
void      terminal_print(terminal *terminal, const char *bytes, size_t length);
void      terminal_resize(terminal *terminal, uint16_t columns, uint16_t rows);
// Moves the view through the history, up when rows is negative; it stops at either end. While the
// view is up, output leaves it where it is.
void      terminal_scroll(terminal *terminal, int32_t rows);
// The view back down where the shell writes.
void      terminal_scroll_bottom(terminal *terminal);
// The wheel at a cell, lines down when positive, up when negative, as ghostty does it: to a program
// that takes the mouse as wheel buttons, on the alternate screen as arrow keys, else through the
// history.
void      terminal_wheel(terminal *terminal, int32_t lines, uint16_t column, uint16_t row);
// The keys terminal_key_encode takes; the rest come as text.
typedef enum {
    TERMINAL_KEY_UP,
    TERMINAL_KEY_DOWN,
    TERMINAL_KEY_LEFT,
    TERMINAL_KEY_RIGHT,
    TERMINAL_KEY_HOME,
    TERMINAL_KEY_END,
    TERMINAL_KEY_PAGE_UP,
    TERMINAL_KEY_PAGE_DOWN,
    TERMINAL_KEY_ENTER,
    TERMINAL_KEY_TAB,
    TERMINAL_KEY_ESCAPE,
    TERMINAL_KEY_BACKSPACE,
    TERMINAL_KEY_DELETE,
} terminal_key;

enum {
    TERMINAL_SHIFT = 1 << 0,
    TERMINAL_CTRL = 1 << 1,
    TERMINAL_ALT = 1 << 2,
};

// A press of key with these modifiers held, as ghostty encodes it in the program's keyboard modes:
// plain, xterm's modifyOtherKeys or kitty's protocol. Outside kitty's protocol, shift+return comes
// as alt+return, the newline in claude code, zsh and fish. Writes at most size bytes; the count
// written, 0 when it does not fit.
size_t    terminal_key_encode(terminal *terminal, terminal_key key, uint16_t modifiers, uint8_t *bytes, size_t size);
// Whether the program takes the mouse, so a press is its, not a selection's.
bool      terminal_mouse_tracked(terminal *terminal);

typedef enum {
    TERMINAL_MOUSE_PRESS,
    TERMINAL_MOUSE_RELEASE,
    TERMINAL_MOUSE_MOTION,
} terminal_mouse_action;

typedef enum {
    TERMINAL_BUTTON_NONE,  // a motion with no button held
    TERMINAL_BUTTON_LEFT,
    TERMINAL_BUTTON_MIDDLE,
    TERMINAL_BUTTON_RIGHT,
} terminal_button;

// A button pressed or let go at a cell, or the mouse moved to one, sent as the program's mouse mode
// reports it; nothing when the mode leaves it out.
void      terminal_mouse_report(terminal *terminal, terminal_mouse_action action, terminal_button button, uint16_t modifiers, uint16_t column, uint16_t row);
// The left button at a cell of the view, as ghostty's selection gesture takes it: a press starts a
// selection, a second and third on the same cell select its word and line, a drag carries it on,
// and a release ends it. A cell drag selects both end cells, as the pointer holds no half cell.
void      terminal_select_press(terminal *terminal, uint16_t column, uint16_t row);
void      terminal_select_drag(terminal *terminal, uint16_t column, uint16_t row);
void      terminal_select_release(terminal *terminal, uint16_t column, uint16_t row);
// The selection as plain text, lines unwrapped; false when nothing is selected. The text is
// freed with terminal_text_free.
bool      terminal_selection_text(terminal *terminal, uint8_t **text, size_t *length);
void      terminal_text_free(uint8_t *text, size_t length);
// bytes as a paste, its control bytes as spaces, between bracketed paste's marks when the program
// has them on. Without them, a line end would run what comes before it: false, and nothing sent.
// terminal_paste_unsafe sends those too. bytes are changed in place.
bool      terminal_paste(terminal *terminal, char *bytes, size_t length);
void      terminal_paste_unsafe(terminal *terminal, char *bytes, size_t length);
// The shell's working folder; once it has ended, the last one seen.
void      terminal_folder(terminal *terminal, char *path, size_t size);
bool      terminal_ended(terminal *terminal);
// Whether a job, not the shell, has the terminal.
bool      terminal_busy(terminal *terminal);
// The theme's base16, 0xRRGGBBAA: base00 to base0F become the 16 ANSI colors and the defaults.
void      terminal_theme_set(terminal *terminal, const uint32_t base16[16]);
// The screen as it stands, in a view whose cells hold the size last given. Only rows that changed
// are written, so the caller keeps the cells as they are from one take to the next.
void      terminal_view_take(terminal *terminal, terminal_view *view);

#endif
