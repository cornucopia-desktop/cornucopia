#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <pty.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <ghostty/vt.h>

#include "terminal.h"

extern char **environ;

enum {
    HISTORY_LINES = 10000,
    SETTLE_MS = 20,  // output this long quiet is a burst's end
};
static const uint64_t DOUBLE_CLICK_NS = 400000000;  // as libsc2ui's DOUBLE_CLICK

static void terminal_free(terminal *opened);

struct terminal {
    int                pty;
    pid_t              shell;
    GhosttyTerminal    vt;
    GhosttyRenderState render;
    GhosttyRenderStateRowIterator row_iterator;
    GhosttyRenderStateRowCells    row_cells;
    const terminal_cell *filled;  // the caller's cells the last view filled, 0 after a resize
    uint32_t           filled_foreground, filled_background;  // the default colors they were filled with
    GhosttyKeyEncoder  key_encoder;
    GhosttyKeyEvent    key_event;
    GhosttyMouseEncoder mouse_encoder;
    GhosttyMouseEvent  mouse_event;
    GhosttySelectionGesture      gesture;  // under lock, as it reads the vt
    GhosttySelectionGestureEvent press, drag, release;
    pthread_mutex_t    lock;  // the vt: the waiting thread writes it, the frame reads it
    uint16_t           columns, rows;
    bool               ended, closed;  // under lock: the shell has ended, the app let go
    char               folder[PATH_MAX];  // under lock: the shell's, as last seen
    char              *answers;  // under lock: the vt's, until unlock_and_answer sends them
    size_t             answers_length;
};

// The vt's answers to the shell's queries.
static void answer(GhosttyTerminal vt, void *userdata, const uint8_t *data, size_t length) {
    (void)vt;
    terminal *terminal = userdata;
    char     *grown = realloc(terminal->answers, terminal->answers_length + length);
    if (!grown)
        return;
    memcpy(grown + terminal->answers_length, data, length);
    terminal->answers = grown, terminal->answers_length += length;
}

// Ends a lock the vt was written under. The answers go outside it, as terminal_wheel's bytes.
static void unlock_and_answer(terminal *terminal) {
    char  *answers = terminal->answers;
    size_t length = terminal->answers_length;
    terminal->answers = nullptr, terminal->answers_length = 0;
    pthread_mutex_unlock(&terminal->lock);
    terminal_send(terminal, answers, length);
    free(answers);
}

// The environment with TERM set, built before the fork, since the child may only exec.
static char **environment_make(void) {
    size_t count = 0;
    while (environ[count])
        count++;
    char **made = calloc(count + 2, sizeof *made);
    if (!made)
        return nullptr;
    size_t kept = 0;
    for (size_t index = 0; index < count; index++)
        if (strncmp(environ[index], "TERM=", 5) != 0)
            made[kept++] = environ[index];
    made[kept] = "TERM=xterm-256color";
    return made;
}

terminal *terminal_open(uint16_t columns, uint16_t rows, const char *folder) {
    terminal *opened = calloc(1, sizeof *opened);
    char    **environment = environment_make();
    if (!opened || !environment)
        goto failed;
    opened->columns = columns, opened->rows = rows;
    snprintf(opened->folder, sizeof opened->folder, "%s", folder);
    if (ghostty_terminal_new(nullptr, &opened->vt, columns, rows) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_render_state_new(nullptr, &opened->render) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_render_state_row_iterator_new(nullptr, &opened->row_iterator) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_render_state_row_cells_new(nullptr, &opened->row_cells) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_key_encoder_new(nullptr, &opened->key_encoder) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_key_event_new(nullptr, &opened->key_event) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_mouse_encoder_new(nullptr, &opened->mouse_encoder) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_mouse_event_new(nullptr, &opened->mouse_event) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_selection_gesture_new(nullptr, &opened->gesture) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_selection_gesture_event_new(nullptr, &opened->press, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_selection_gesture_event_new(nullptr, &opened->drag, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG) != GHOSTTY_SUCCESS)
        goto failed;
    if (ghostty_selection_gesture_event_new(nullptr, &opened->release, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE) != GHOSTTY_SUCCESS)
        goto failed;
    ghostty_mouse_encoder_set(opened->mouse_encoder, GHOSTTY_MOUSE_ENCODER_OPT_TRACK_LAST_CELL, &(bool){true});
    ghostty_selection_gesture_event_set(opened->press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, &DOUBLE_CLICK_NS);
    ghostty_terminal_set(opened->vt, GHOSTTY_TERMINAL_OPT_USERDATA, opened);
    ghostty_terminal_set(opened->vt, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void *)answer);
    size_t history_bytes = SIZE_MAX, history_lines = HISTORY_LINES;  // its byte default holds one page
    ghostty_terminal_set(opened->vt, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &history_bytes);
    ghostty_terminal_set(opened->vt, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &history_lines);
    pthread_mutex_init(&opened->lock, nullptr);

    const char    *shell = getenv("SHELL");
    char          *line[] = {(char *)(shell && shell[0] ? shell : "/bin/sh"), nullptr};
    struct winsize size = {.ws_col = columns, .ws_row = rows};
    pid_t          child = forkpty(&opened->pty, nullptr, nullptr, &size);
    if (child == 0) {
        if (chdir(folder) != 0)
            _exit(127);
        execve(line[0], line, environment);
        _exit(127);
    }
    free(environment);
    if (child < 0) {
        environment = nullptr;
        goto failed;
    }
    opened->shell = child;
    return opened;

failed:
    free(environment);
    terminal_free(opened);
    return nullptr;
}

// Whichever of the waiting thread and terminal_close comes last frees it, and only then reaps the
// shell, so the pid terminal_close hangs up is never another process's.
static void terminal_let_go(terminal *terminal, bool *mine) {
    pthread_mutex_lock(&terminal->lock);
    *mine = true;
    bool last = terminal->ended && terminal->closed;
    pthread_mutex_unlock(&terminal->lock);
    if (last) {
        waitpid(terminal->shell, nullptr, 0);
        close(terminal->pty);
        pthread_mutex_destroy(&terminal->lock);
        terminal_free(terminal);
    }
}

void terminal_close(terminal *terminal) {
    kill(terminal->shell, SIGHUP);
    terminal_let_go(terminal, &terminal->closed);
}

static void terminal_free(terminal *opened) {
    if (opened && opened->release)
        ghostty_selection_gesture_event_free(opened->release);
    if (opened && opened->drag)
        ghostty_selection_gesture_event_free(opened->drag);
    if (opened && opened->press)
        ghostty_selection_gesture_event_free(opened->press);
    if (opened && opened->gesture)
        ghostty_selection_gesture_free(opened->gesture, opened->vt);
    if (opened && opened->mouse_event)
        ghostty_mouse_event_free(opened->mouse_event);
    if (opened && opened->mouse_encoder)
        ghostty_mouse_encoder_free(opened->mouse_encoder);
    if (opened && opened->key_event)
        ghostty_key_event_free(opened->key_event);
    if (opened && opened->key_encoder)
        ghostty_key_encoder_free(opened->key_encoder);
    if (opened && opened->row_cells)
        ghostty_render_state_row_cells_free(opened->row_cells);
    if (opened && opened->row_iterator)
        ghostty_render_state_row_iterator_free(opened->row_iterator);
    if (opened && opened->render)
        ghostty_render_state_free(opened->render);
    if (opened && opened->vt)
        ghostty_terminal_free(opened->vt);
    if (opened)
        free(opened->answers);
    free(opened);
}

// The shell's folder as it is now. /proc has none once the shell has ended, so the last one stays.
static void folder_look(terminal *terminal) {
    char link[64];
    snprintf(link, sizeof link, "/proc/%d/cwd", terminal->shell);
    pthread_mutex_lock(&terminal->lock);
    ssize_t length = readlink(link, terminal->folder, sizeof terminal->folder - 1);
    if (length > 0)
        terminal->folder[length] = 0;
    pthread_mutex_unlock(&terminal->lock);
}

// Whether a read returns at once, waiting up to timeout_ms for that.
static bool pty_ready(terminal *terminal, int timeout_ms) {
    struct pollfd waiting = {.fd = terminal->pty, .events = POLLIN};
    return poll(&waiting, 1, timeout_ms) > 0;
}

static ssize_t pty_read(terminal *terminal, uint8_t *bytes, size_t size) {
    ssize_t length;
    do
        length = read(terminal->pty, bytes, size);
    while (length < 0 && errno == EINTR);
    return length;
}

bool terminal_wait(terminal *terminal) {
    if (!pty_ready(terminal, SETTLE_MS))
        folder_look(terminal);  // for terminal_folder, should the shell end before it asks
    uint8_t bytes[65536];
    ssize_t length = pty_read(terminal, bytes, sizeof bytes);
    if (length <= 0) {  // EIO once the shell has ended
        terminal_let_go(terminal, &terminal->ended);
        return false;
    }
    while ((size_t)length < sizeof bytes && pty_ready(terminal, 0)) {
        ssize_t more = pty_read(terminal, bytes + length, sizeof bytes - length);
        if (more <= 0)
            break;  // the next wait reads the end again
        length += more;
    }
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_vt_write(terminal->vt, bytes, length);
    unlock_and_answer(terminal);
    return true;
}

bool terminal_ended(terminal *terminal) {
    pthread_mutex_lock(&terminal->lock);
    bool ended = terminal->ended;
    pthread_mutex_unlock(&terminal->lock);
    return ended;
}

void terminal_send(terminal *terminal, const char *bytes, size_t length) {
    while (length > 0) {
        ssize_t written = write(terminal->pty, bytes, length);
        if (written < 0 && errno == EINTR)
            continue;
        if (written <= 0)
            return;
        bytes += written, length -= written;
    }
}

void terminal_print(terminal *terminal, const char *bytes, size_t length) {
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_vt_write(terminal->vt, (const uint8_t *)"\r\x1b[K", 4);
    while (length > 0) {
        const char *newline = memchr(bytes, '\n', length);
        size_t      line = newline ? (size_t)(newline - bytes) : length;
        ghostty_terminal_vt_write(terminal->vt, (const uint8_t *)bytes, line);
        ghostty_terminal_vt_write(terminal->vt, (const uint8_t *)"\r\n", 2);
        bytes += line + (newline != nullptr), length -= line + (newline != nullptr);
    }
    unlock_and_answer(terminal);
    kill(terminal->shell, SIGWINCH);
}

void terminal_folder(terminal *terminal, char *path, size_t size) {
    folder_look(terminal);
    pthread_mutex_lock(&terminal->lock);
    snprintf(path, size, "%s", terminal->folder);
    pthread_mutex_unlock(&terminal->lock);
}

// The shell leads its own process group; a job in the foreground has another.
bool terminal_busy(terminal *terminal) {
    pid_t group = tcgetpgrp(terminal->pty);
    return group > 0 && group != terminal->shell;
}

void terminal_resize(terminal *terminal, uint16_t columns, uint16_t rows) {
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_resize(terminal->vt, columns, rows, 0, 0);
    terminal->columns = columns, terminal->rows = rows;
    terminal->filled = nullptr;
    unlock_and_answer(terminal);  // a program may ask to be told of its size
    struct winsize size = {.ws_col = columns, .ws_row = rows};
    ioctl(terminal->pty, TIOCSWINSZ, &size);
}

static void scroll_viewport(terminal *terminal, GhosttyTerminalScrollViewport behavior) {
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_scroll_viewport(terminal->vt, behavior);
    pthread_mutex_unlock(&terminal->lock);
}

void terminal_scroll(terminal *terminal, int32_t rows) {
    scroll_viewport(terminal, (GhosttyTerminalScrollViewport){.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, .value.delta = rows});
}

void terminal_scroll_bottom(terminal *terminal) {
    scroll_viewport(terminal, (GhosttyTerminalScrollViewport){.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM});
}

static_assert(TERMINAL_SHIFT == GHOSTTY_MODS_SHIFT && TERMINAL_CTRL == GHOSTTY_MODS_CTRL && TERMINAL_ALT == GHOSTTY_MODS_ALT);
static const uint16_t MODIFIERS = TERMINAL_SHIFT | TERMINAL_CTRL | TERMINAL_ALT;

static const GhosttyKey GHOSTTY_KEYS[] = {
    [TERMINAL_KEY_UP] = GHOSTTY_KEY_ARROW_UP,
    [TERMINAL_KEY_DOWN] = GHOSTTY_KEY_ARROW_DOWN,
    [TERMINAL_KEY_LEFT] = GHOSTTY_KEY_ARROW_LEFT,
    [TERMINAL_KEY_RIGHT] = GHOSTTY_KEY_ARROW_RIGHT,
    [TERMINAL_KEY_HOME] = GHOSTTY_KEY_HOME,
    [TERMINAL_KEY_END] = GHOSTTY_KEY_END,
    [TERMINAL_KEY_PAGE_UP] = GHOSTTY_KEY_PAGE_UP,
    [TERMINAL_KEY_PAGE_DOWN] = GHOSTTY_KEY_PAGE_DOWN,
    [TERMINAL_KEY_ENTER] = GHOSTTY_KEY_ENTER,
    [TERMINAL_KEY_TAB] = GHOSTTY_KEY_TAB,
    [TERMINAL_KEY_ESCAPE] = GHOSTTY_KEY_ESCAPE,
    [TERMINAL_KEY_BACKSPACE] = GHOSTTY_KEY_BACKSPACE,
    [TERMINAL_KEY_DELETE] = GHOSTTY_KEY_DELETE,
};

static const GhosttyMouseAction GHOSTTY_MOUSE_ACTIONS[] = {
    [TERMINAL_MOUSE_PRESS] = GHOSTTY_MOUSE_ACTION_PRESS,
    [TERMINAL_MOUSE_RELEASE] = GHOSTTY_MOUSE_ACTION_RELEASE,
    [TERMINAL_MOUSE_MOTION] = GHOSTTY_MOUSE_ACTION_MOTION,
};

static const GhosttyMouseButton GHOSTTY_BUTTONS[] = {
    [TERMINAL_BUTTON_LEFT] = GHOSTTY_MOUSE_BUTTON_LEFT,
    [TERMINAL_BUTTON_MIDDLE] = GHOSTTY_MOUSE_BUTTON_MIDDLE,
    [TERMINAL_BUTTON_RIGHT] = GHOSTTY_MOUSE_BUTTON_RIGHT,
};

// Under lock: a press of key, as the program's keyboard modes encode it; 0 when it does not fit.
static size_t key_encode(terminal *terminal, GhosttyKey key, GhosttyMods modifiers, uint8_t *bytes, size_t size) {
    size_t written = 0;
    ghostty_key_encoder_set_from_terminal(terminal->key_encoder, terminal->vt);
    ghostty_key_event_set_key(terminal->key_event, key);
    ghostty_key_event_set_mods(terminal->key_event, modifiers);
    if (ghostty_key_encoder_encode(terminal->key_encoder, terminal->key_event, bytes, size, &written) != GHOSTTY_SUCCESS)
        return 0;
    return written;
}

// Under lock: the mouse event as the program's mouse mode encodes it, on a grid of cells; 0 when
// the mode leaves it out or it does not fit.
static size_t mouse_encode(terminal *terminal, uint8_t *bytes, size_t size) {
    GhosttyMouseEncoderSize grid = GHOSTTY_INIT_SIZED(GhosttyMouseEncoderSize);
    grid.screen_width = terminal->columns, grid.screen_height = terminal->rows;
    grid.cell_width = 1, grid.cell_height = 1;
    ghostty_mouse_encoder_set_from_terminal(terminal->mouse_encoder, terminal->vt);
    ghostty_mouse_encoder_set(terminal->mouse_encoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &grid);
    size_t written = 0;
    if (ghostty_mouse_encoder_encode(terminal->mouse_encoder, terminal->mouse_event, bytes, size, &written) != GHOSTTY_SUCCESS)
        return 0;
    return written;
}

// Under lock: one wheel button press a line at the cell.
static size_t wheel_reports(terminal *terminal, int32_t lines, uint16_t column, uint16_t row, uint8_t *bytes, size_t size) {
    ghostty_mouse_event_set_action(terminal->mouse_event, GHOSTTY_MOUSE_ACTION_PRESS);
    ghostty_mouse_event_set_button(terminal->mouse_event, lines < 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE);
    ghostty_mouse_event_set_mods(terminal->mouse_event, 0);
    ghostty_mouse_event_set_position(terminal->mouse_event, (GhosttyMousePosition){.x = column + 0.5f, .y = row + 0.5f});
    size_t length = 0;
    for (int32_t line = 0; line < abs(lines); line++) {
        size_t written = mouse_encode(terminal, bytes + length, size - length);
        if (written == 0)
            break;
        length += written;
    }
    return length;
}

// Under lock: an arrow key a line.
static size_t wheel_arrows(terminal *terminal, int32_t lines, uint8_t *bytes, size_t size) {
    GhosttyKey key = lines < 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN;
    size_t     length = 0;
    for (int32_t line = 0; line < abs(lines); line++) {
        size_t written = key_encode(terminal, key, 0, bytes + length, size - length);
        if (written == 0)
            break;
        length += written;
    }
    return length;
}

size_t terminal_key_encode(terminal *terminal, terminal_key key, uint16_t modifiers, uint8_t *bytes, size_t size) {
    if ((size_t)key >= sizeof GHOSTTY_KEYS / sizeof *GHOSTTY_KEYS)
        return 0;
    modifiers &= MODIFIERS;
    GhosttyKittyKeyFlags kitty = GHOSTTY_KITTY_KEY_DISABLED;
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &kitty);
    size_t written = key_encode(terminal, GHOSTTY_KEYS[key], modifiers, bytes, size);
    pthread_mutex_unlock(&terminal->lock);
    if (key == TERMINAL_KEY_ENTER && modifiers == TERMINAL_SHIFT && kitty == GHOSTTY_KITTY_KEY_DISABLED && size >= 2)
        bytes[0] = '\x1b', bytes[1] = '\r', written = 2;
    return written;
}

void terminal_wheel(terminal *terminal, int32_t lines, uint16_t column, uint16_t row) {
    uint8_t                   bytes[4096];
    size_t                    length = 0;
    bool                      tracking = false;
    GhosttyTerminalScreen     screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY;
    GhosttyTerminalModeConfig alternate_scroll = {.mode = GHOSTTY_MODE_MOUSE_ALTERNATE_SCROLL};
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_MODE, &alternate_scroll);
    if (tracking)
        length = wheel_reports(terminal, lines, column, row, bytes, sizeof bytes);
    else if (screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE && alternate_scroll.value)
        length = wheel_arrows(terminal, lines, bytes, sizeof bytes);
    else
        ghostty_terminal_scroll_viewport(terminal->vt, (GhosttyTerminalScrollViewport){.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, .value.delta = lines});
    pthread_mutex_unlock(&terminal->lock);
    terminal_send(terminal, (const char *)bytes, length);  // outside the lock: a full pty waits on the reader, which takes it
}

bool terminal_mouse_tracked(terminal *terminal) {
    bool tracking = false;
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
    pthread_mutex_unlock(&terminal->lock);
    return tracking;
}

void terminal_mouse_report(terminal *terminal, terminal_mouse_action action, terminal_button button, uint16_t modifiers, uint16_t column, uint16_t row) {
    if ((size_t)action >= sizeof GHOSTTY_MOUSE_ACTIONS / sizeof *GHOSTTY_MOUSE_ACTIONS ||
        (button != TERMINAL_BUTTON_NONE && (size_t)button >= sizeof GHOSTTY_BUTTONS / sizeof *GHOSTTY_BUTTONS))
        return;
    uint8_t bytes[64];
    bool    held = action != TERMINAL_MOUSE_RELEASE && button != TERMINAL_BUTTON_NONE;
    pthread_mutex_lock(&terminal->lock);
    ghostty_mouse_encoder_set(terminal->mouse_encoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held);
    ghostty_mouse_event_set_action(terminal->mouse_event, GHOSTTY_MOUSE_ACTIONS[action]);
    if (button == TERMINAL_BUTTON_NONE)
        ghostty_mouse_event_clear_button(terminal->mouse_event);
    else
        ghostty_mouse_event_set_button(terminal->mouse_event, GHOSTTY_BUTTONS[button]);
    ghostty_mouse_event_set_mods(terminal->mouse_event, modifiers & MODIFIERS);
    ghostty_mouse_event_set_position(terminal->mouse_event, (GhosttyMousePosition){.x = column + 0.5f, .y = row + 0.5f});
    size_t length = mouse_encode(terminal, bytes, sizeof bytes);
    pthread_mutex_unlock(&terminal->lock);
    terminal_send(terminal, (const char *)bytes, length);  // outside the lock, as terminal_wheel's
}

// Under lock: the cell at a column and row of the view.
static GhosttyResult view_ref(terminal *terminal, uint16_t column, uint16_t row, GhosttyGridRef *ref) {
    GhosttyPoint point = {.tag = GHOSTTY_POINT_TAG_VIEWPORT, .value.coordinate = {.x = column, .y = row}};
    return ghostty_terminal_grid_ref(terminal->vt, point, ref);
}

// The gesture's positions are in cells, as the pointer's are.
void terminal_select_press(terminal *terminal, uint16_t column, uint16_t row) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    uint64_t               time = (uint64_t)now.tv_sec * 1000000000 + (uint64_t)now.tv_nsec;
    GhosttySurfacePosition position = {.x = column, .y = row};
    GhosttyGridRef         ref;
    GhosttySelection       selection;
    pthread_mutex_lock(&terminal->lock);
    if (view_ref(terminal, column, row, &ref) == GHOSTTY_SUCCESS) {
        ghostty_selection_gesture_event_set(terminal->press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref);
        ghostty_selection_gesture_event_set(terminal->press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position);
        ghostty_selection_gesture_event_set(terminal->press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, &time);
        // a single press selects nothing yet, and lets go of the last selection
        if (ghostty_selection_gesture_event(terminal->gesture, terminal->vt, terminal->press, &selection) == GHOSTTY_SUCCESS)
            ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
        else
            ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_SELECTION, nullptr);
    }
    pthread_mutex_unlock(&terminal->lock);
}

void terminal_select_drag(terminal *terminal, uint16_t column, uint16_t row) {
    GhosttySurfacePosition          position = {.x = column, .y = row};
    GhosttySelectionGestureGeometry geometry = {.columns = terminal->columns, .cell_width = 1, .screen_height = terminal->rows};
    GhosttySelectionGestureBehavior behavior = GHOSTTY_SELECTION_GESTURE_BEHAVIOR_CELL;
    GhosttyGridRef                  ref;
    GhosttySelection                selection;
    pthread_mutex_lock(&terminal->lock);
    if (view_ref(terminal, column, row, &ref) == GHOSTTY_SUCCESS) {
        ghostty_selection_gesture_event_set(terminal->drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref);
        ghostty_selection_gesture_event_set(terminal->drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position);
        ghostty_selection_gesture_event_set(terminal->drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry);
        GhosttyResult made = ghostty_selection_gesture_event(terminal->gesture, terminal->vt, terminal->drag, &selection);
        ghostty_selection_gesture_get(terminal->gesture, terminal->vt, GHOSTTY_SELECTION_GESTURE_DATA_BEHAVIOR, &behavior);
        // ghostty keeps an end cell by which half of it the pointer is on; ours has no halves
        if (behavior == GHOSTTY_SELECTION_GESTURE_BEHAVIOR_CELL) {
            selection = (GhosttySelection){.end = ref};
            made = ghostty_selection_gesture_get(terminal->gesture, terminal->vt, GHOSTTY_SELECTION_GESTURE_DATA_ANCHOR, &selection.start);
        }
        if (made == GHOSTTY_SUCCESS)
            ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
    }
    pthread_mutex_unlock(&terminal->lock);
}

void terminal_select_release(terminal *terminal, uint16_t column, uint16_t row) {
    GhosttyGridRef ref;
    pthread_mutex_lock(&terminal->lock);
    bool found = view_ref(terminal, column, row, &ref) == GHOSTTY_SUCCESS;
    ghostty_selection_gesture_event_set(terminal->release, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, found ? &ref : nullptr);
    ghostty_selection_gesture_event(terminal->gesture, terminal->vt, terminal->release, nullptr);
    pthread_mutex_unlock(&terminal->lock);
}

bool terminal_selection_text(terminal *terminal, uint8_t **text, size_t *length) {
    GhosttyFormatter formatter = nullptr;
    GhosttySelection selection;
    bool             unwrap = true, taken = false;
    pthread_mutex_lock(&terminal->lock);
    if (ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS &&
        ghostty_formatter_terminal_new(nullptr, &formatter, terminal->vt) == GHOSTTY_SUCCESS) {
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap);
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection);
        taken = ghostty_formatter_format_alloc(formatter, nullptr, text, length) == GHOSTTY_SUCCESS;
        ghostty_formatter_free(formatter);
    }
    pthread_mutex_unlock(&terminal->lock);
    return taken;
}

void terminal_text_free(uint8_t *text, size_t length) {
    ghostty_free(nullptr, text, length);
}

static bool paste_bracketed(terminal *terminal) {
    GhosttyTerminalModeConfig bracketed = {.mode = GHOSTTY_MODE_BRACKETED_PASTE};
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_MODE, &bracketed);
    pthread_mutex_unlock(&terminal->lock);
    return bracketed.value;
}

// Outside the lock, as terminal_wheel's send.
static void paste_send(terminal *terminal, char *bytes, size_t length, bool bracketed) {
    size_t needed = 0;
    if (ghostty_paste_encode(bytes, length, bracketed, nullptr, 0, &needed) != GHOSTTY_OUT_OF_SPACE)
        return;  // nothing to send
    uint8_t *encoded = malloc(needed);
    if (encoded && ghostty_paste_encode(bytes, length, bracketed, encoded, needed, &needed) == GHOSTTY_SUCCESS) {
        terminal_scroll_bottom(terminal);
        terminal_send(terminal, (const char *)encoded, needed);
    }
    free(encoded);
}

bool terminal_paste(terminal *terminal, char *bytes, size_t length) {
    bool bracketed = paste_bracketed(terminal);
    if (!bracketed && !ghostty_paste_is_safe(bytes, length))
        return false;
    paste_send(terminal, bytes, length, bracketed);
    return true;
}

void terminal_paste_unsafe(terminal *terminal, char *bytes, size_t length) {
    paste_send(terminal, bytes, length, paste_bracketed(terminal));
}

static uint32_t word(GhosttyColorRgb color) {
    return (uint32_t)color.r << 24 | (uint32_t)color.g << 16 | (uint32_t)color.b << 8 | 0xff;
}

static GhosttyColorRgb color_from_word(uint32_t word) {
    return (GhosttyColorRgb){.r = word >> 24, .g = word >> 16 & 0xff, .b = word >> 8 & 0xff};
}

// The base16 slot of each ANSI color, as base16-shell maps them.
static const uint8_t ANSI_BASE16[16] = {0x0, 0x8, 0xB, 0xA, 0xD, 0xE, 0xC, 0x5, 0x3, 0x8, 0xB, 0xA, 0xD, 0xE, 0xC, 0x7};

void terminal_theme_set(terminal *terminal, const uint32_t base16[16]) {
    GhosttyColorRgb palette[256];
    GhosttyColorRgb foreground = color_from_word(base16[0x5]), background = color_from_word(base16[0x0]);
    pthread_mutex_lock(&terminal->lock);
    ghostty_terminal_get(terminal->vt, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, palette);
    for (size_t index = 0; index < 16; index++)
        palette[index] = color_from_word(base16[ANSI_BASE16[index]]);
    ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, palette);
    ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground);
    ghostty_terminal_set(terminal->vt, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background);
    pthread_mutex_unlock(&terminal->lock);
}

// One cell: its text, its colors with inverse applied, its face and its width.
static terminal_cell cell_take(GhosttyRenderStateRowCells cells, const GhosttyRenderStateColors *colors) {
    terminal_cell taken = {0};
    uint32_t      length = 0;
    ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &length);
    if (length > 0) {
        uint32_t               codepoints[16];
        GhosttyCodepointBuffer graphemes = {.ptr = codepoints, .cap = 16};
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &graphemes);
        taken.codepoint = codepoints[0];
    }
    GhosttyColorRgb foreground = colors->foreground, background = colors->background;
    if (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &foreground) == GHOSTTY_SUCCESS)
        taken.flags |= TERMINAL_OWN_FOREGROUND;
    if (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &background) == GHOSTTY_SUCCESS)
        taken.flags |= TERMINAL_OWN_BACKGROUND;
    GhosttyStyle style;
    ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style);
    if (style.flags & GHOSTTY_STYLE_FLAG_INVERSE) {
        GhosttyColorRgb swapped = foreground;
        foreground = background, background = swapped;
        taken.flags |= TERMINAL_OWN_FOREGROUND | TERMINAL_OWN_BACKGROUND;
    }
    if (style.flags & GHOSTTY_STYLE_FLAG_BOLD)
        taken.flags |= TERMINAL_BOLD;
    if (style.flags & GHOSTTY_STYLE_FLAG_ITALIC)
        taken.flags |= TERMINAL_ITALIC;
    if (GHOSTTY_STYLE_UNDERLINE(style) != GHOSTTY_SGR_UNDERLINE_NONE)
        taken.flags |= TERMINAL_UNDERLINE;
    taken.foreground = word(foreground), taken.background = word(background);
    GhosttyCell     raw;
    GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
    if (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS)
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
    if (wide == GHOSTTY_CELL_WIDE_WIDE)
        taken.flags |= TERMINAL_WIDE;
    if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD)
        taken.flags |= TERMINAL_SPACER;
    return taken;
}

// The iterator's row, its selection marked, into cells.
static void row_take(terminal *terminal, const GhosttyRenderStateColors *colors, terminal_cell *cells) {
    ghostty_render_state_row_get(terminal->row_iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &terminal->row_cells);
    uint16_t column = 0;
    for (; column < terminal->columns && ghostty_render_state_row_cells_next(terminal->row_cells); column++)
        cells[column] = cell_take(terminal->row_cells, colors);
    if (column < terminal->columns)
        memset(cells + column, 0, sizeof *cells * (terminal->columns - column));
    GhosttyRenderStateRowSelection selected = GHOSTTY_INIT_SIZED(GhosttyRenderStateRowSelection);
    if (ghostty_render_state_row_get(terminal->row_iterator, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selected) == GHOSTTY_SUCCESS)
        for (uint16_t column = selected.start_x; column <= selected.end_x && column < terminal->columns; column++)
            cells[column].flags |= TERMINAL_SELECTED;
}

// Marks every row dirty when the cells or the default colors are not the last view's. The vt does
// not do so for a new default color, which inverse cells hold.
static void cells_refill(terminal *terminal, const GhosttyRenderStateColors *colors, terminal_cell *cells) {
    uint32_t foreground = word(colors->foreground), background = word(colors->background);
    if (cells == terminal->filled && foreground == terminal->filled_foreground && background == terminal->filled_background)
        return;
    GhosttyRenderStateDirty full = GHOSTTY_RENDER_STATE_DIRTY_FULL;
    ghostty_render_state_set(terminal->render, GHOSTTY_RENDER_STATE_OPT_DIRTY, &full);
    memset(cells, 0, sizeof *cells * terminal->columns * terminal->rows);
    terminal->filled = cells, terminal->filled_foreground = foreground, terminal->filled_background = background;
}

void terminal_view_take(terminal *terminal, terminal_view *view) {
    GhosttyRenderStateColors colors = GHOSTTY_INIT_SIZED(GhosttyRenderStateColors);
    GhosttyRenderStateCursor cursor = GHOSTTY_INIT_SIZED(GhosttyRenderStateCursor);
    pthread_mutex_lock(&terminal->lock);
    GhosttyResult updated = ghostty_render_state_update(terminal->render, terminal->vt);
    pthread_mutex_unlock(&terminal->lock);
    if (updated != GHOSTTY_SUCCESS)
        return;  // its rows stay dirty for the next view
    ghostty_render_state_get(terminal->render, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors);
    ghostty_render_state_get(terminal->render, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor);
    cells_refill(terminal, &colors, view->cells);
    ghostty_render_state_get(terminal->render, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &terminal->row_iterator);
    uint16_t row;
    while (ghostty_render_state_row_iterator_next_dirty(terminal->row_iterator, &row) && row < terminal->rows)
        row_take(terminal, &colors, view->cells + (size_t)row * terminal->columns);
    view->cursor_shown = cursor.visible && cursor.viewport_has_value;
    view->cursor_column = cursor.viewport_x, view->cursor_row = cursor.viewport_y;
    ghostty_render_state_clean(terminal->render);
}
