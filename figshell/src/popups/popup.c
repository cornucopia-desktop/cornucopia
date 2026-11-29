#include "popup.h"

#include <poll.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "forms.h"

enum { SYNC_WAIT_MILLISECONDS = 1000, IDLE_TICK_RATE = 30 };

static void text_copy(char *field, size_t size, const char *text) {
    strncpy(field, text, size - 1);
    field[size - 1] = 0;
}

// figshell.conf's (look :theme :font :cells), which take global.conf's by from; the shipped global.conf's
// for a key it lacks, as the bar does. A file that will not read has no keys.
static const char *look_text(forms_file *config, forms_file *global, const char *key) {
    const char *text = forms_find_text(config, key);
    return *text ? text : forms_find_text(global, key);
}

// :cells as look_text finds it, moved into 6 to 200; 0, sc2's "the host's size", when neither file has a whole number.
static uint16_t look_cells(forms_file *config, forms_file *global) {
    int64_t cells = 0;
    if (!forms_integer_clamped(forms_find(config, "cells"), 6, 200, &cells))
        forms_integer_clamped(forms_find(global, "cells"), 6, 200, &cells);
    return (uint16_t)cells;
}

static void look_read(sc2_screen *screen) {
    char path[4096] = "";
    forms_path("~/.config/figshell/figshell.conf", path, sizeof path);
    forms_file *config = forms_read(path), *global = forms_read("/usr/share/fig/global.conf");
    text_copy(screen->scheme_path, sizeof screen->scheme_path, look_text(config, global, "theme"));
    text_copy(screen->font_path, sizeof screen->font_path, look_text(config, global, "font"));
    screen->font_size = look_cells(config, global);
    forms_close(config);
    forms_close(global);
}

static int64_t milliseconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// A message points into its own buffer, so a copy points its fields into the copy's.
static void message_keep(struct kipp_message *kept, const struct kipp_message *message) {
    *kept = *message;
    ptrdiff_t moved = kept->buffer - message->buffer;
    kept->verb += moved;
    kept->topic += moved;
    for (int index = 0; index < kept->field_count; index++) {
        kept->field[index].key += moved;
        kept->field[index].value += moved;
    }
}

static struct kipp_message *fact_find(popup *popup, const char *topic) {
    for (int index = 0; index < popup->fact_count; index++)
        if (strcmp(popup->facts[index].topic, topic) == 0)
            return &popup->facts[index];
    return NULL;
}

static void fact_take(popup *popup, const struct kipp_message *message) {
    struct kipp_message *fact = fact_find(popup, message->topic);
    if (strcmp(message->verb, "retain") == 0) {
        if (!fact && popup->fact_count < POPUP_FACT_CAPACITY)
            fact = &popup->facts[popup->fact_count++];
        if (fact)
            message_keep(fact, message);
    } else if (strcmp(message->verb, "delete") == 0 && fact) {
        int last = --popup->fact_count;
        if (fact != &popup->facts[last])
            message_keep(fact, &popup->facts[last]);
    }
}

int popup_open(popup *popup, int argc, char **argv, const char *const *patterns, int pattern_count) {
    memset(popup, 0, sizeof *popup);
    if (argc < 2 || !(popup->screen = sc2_open()))
        return 0;
    look_read(popup->screen);
    popup->screen->idle_tick_rate = IDLE_TICK_RATE;  // so kippsrv's changes show without input
    if (pattern_count == 0)
        return 1;
    if (!(popup->kipp = kipp_open(argv[1], "popup")))
        return 0;
    for (int index = 0; index < pattern_count; index++)
        kipp_subscribe(popup->kipp, patterns[index]);
    struct kipp_message message;
    int64_t deadline = milliseconds() + SYNC_WAIT_MILLISECONDS;
    for (int synced = 0; synced < pattern_count && milliseconds() < deadline;) {
        int received = kipp_receive(popup->kipp, &message);
        if (received < 0)
            return 0;
        if (received == 0) {
            poll(&(struct pollfd){.fd = kipp_descriptor(popup->kipp), .events = POLLIN}, 1, 50);
            continue;
        }
        if (strcmp(message.verb, "sync") == 0)
            synced++;
        else
            fact_take(popup, &message);
    }
    return 1;
}

void popup_place(popup *popup, uint8_t position, int columns, int rows) {
    sc2_screen *screen = popup->screen;
    popup->columns = columns;
    popup->rows = rows;
    screen->surface_kind = SC2_SURFACE_POPUP;
    screen->surface_position = position;
    screen->surface_columns = (uint16_t)(columns + 2);
    screen->surface_rows = (uint16_t)(rows + 2);
    screen->surface_close_on_leave = 1;
}

static sc2_cell cell(uint32_t codepoint, uint32_t style) {
    return codepoint << SC2_CELL_CODEPOINT_SHIFT | style << SC2_CELL_STYLE_SHIFT;
}

// Any cell of the window, border included.
static void cell_put(popup *popup, int column, int row, uint32_t codepoint, uint32_t style) {
    sc2_screen *screen = popup->screen;
    if (column >= 0 && row >= 0 && column < screen->columns && row < screen->rows)
        screen->cells[row * screen->columns + column] = cell(codepoint, style);
}

static void frame_draw(popup *popup) {
    sc2_screen *screen = popup->screen;
    const uint32_t *palette = screen->host_palette;
    uint32_t behind = palette[1];
    screen->styles[STYLE_TEXT] = (sc2_style){.foreground = palette[5], .background = behind};
    screen->styles[STYLE_DIM] = (sc2_style){.foreground = palette[4], .background = behind};
    screen->styles[STYLE_HEAD] = (sc2_style){.foreground = palette[13], .background = behind};
    screen->styles[STYLE_SELECTED] = (sc2_style){.foreground = palette[0], .background = palette[13]};
    screen->styles[STYLE_URGENT] = (sc2_style){.foreground = palette[8], .background = behind};
    screen->styles[STYLE_TROUGH] = (sc2_style){.foreground = palette[2], .background = behind};
    int columns = screen->columns, rows = screen->rows;
    screen->nodes[0] = (sc2_node){.kind = SC2_NODE_CELLS, .columns = columns, .rows = rows,
                                  .content_width = columns, .content_height = rows};
    for (int index = 0; index < columns * rows; index++)
        screen->cells[index] = cell(' ', STYLE_TEXT);
    for (int column = 1; column < columns - 1; column++) {
        cell_put(popup, column, 0, 0x2500, STYLE_HEAD);
        cell_put(popup, column, rows - 1, 0x2500, STYLE_HEAD);
    }
    for (int row = 1; row < rows - 1; row++) {
        cell_put(popup, 0, row, 0x2502, STYLE_HEAD);
        cell_put(popup, columns - 1, row, 0x2502, STYLE_HEAD);
    }
    cell_put(popup, 0, 0, 0x256d, STYLE_HEAD);
    cell_put(popup, columns - 1, 0, 0x256e, STYLE_HEAD);
    cell_put(popup, 0, rows - 1, 0x2570, STYLE_HEAD);
    cell_put(popup, columns - 1, rows - 1, 0x256f, STYLE_HEAD);
}

int popup_tick(popup *popup) {
    int first = popup->screen->columns == 0;
    if (!sc2_tick(popup->screen))
        return 0;
    if (first) {
        memcpy(popup->keys_seen, popup->screen->key_transitions, sizeof popup->keys_seen);
        popup->clicks_seen = popup->screen->mouse_transitions[SC2_MOUSE_LEFT];
    }
    struct kipp_message message;
    while (popup->kipp && kipp_receive(popup->kipp, &message) > 0)
        fact_take(popup, &message);
    frame_draw(popup);
    return 1;
}

const struct kipp_message *popup_fact(const popup *popup, const char *topic) {
    return fact_find((struct popup *)popup, topic);
}

const char *popup_field(const struct kipp_message *fact, const char *key) {
    const char *value = kipp_value(fact, key);
    return value ? value : "";
}

void popup_publish(popup *popup, const char *topic, ...) {
    if (!popup->kipp)
        return;
    struct kipp_record record;
    kipp_begin(&record, "publish", topic);
    va_list pairs;
    va_start(pairs, topic);
    for (const char *key; (key = va_arg(pairs, const char *));)
        kipp_add(&record, key, "%s", va_arg(pairs, const char *));
    va_end(pairs);
    kipp_send(popup->kipp, kipp_text(&record));
}

int popup_typed(popup *popup, uint32_t *codepoint) {
    if (popup->text_read == popup->screen->text_write_index)
        return 0;
    *codepoint = popup->screen->text[popup->text_read++ % SC2_TEXT_CAPACITY];
    return 1;
}

// A count that moved by two went down and up between ticks.
static int went_down(uint8_t *seen, uint8_t now) {
    uint8_t moved = (uint8_t)(now - *seen);
    *seen = now;
    return moved >= 2 || (moved == 1 && now % 2 == 1);
}

int popup_pressed(popup *popup, int scancode) {
    return went_down(&popup->keys_seen[scancode], popup->screen->key_transitions[scancode]);
}

int popup_clicked(popup *popup, int *column, int *row) {
    sc2_screen *screen = popup->screen;
    if (!went_down(&popup->clicks_seen, screen->mouse_transitions[SC2_MOUSE_LEFT]) || screen->mouse_node == SC2_MOUSE_OUTSIDE)
        return 0;
    *column = screen->mouse_column / 8 - 1;
    *row = screen->mouse_row / 8 - 1;
    return *column >= 0 && *row >= 0 && *column < popup->columns && *row < popup->rows;
}

// The next codepoint of UTF-8 text; a bad byte stands for itself.
static uint32_t utf8_next(const char **text) {
    const unsigned char *bytes = (const unsigned char *)*text;
    int count = bytes[0] < 0xc0 ? 1 : bytes[0] < 0xe0 ? 2 : bytes[0] < 0xf0 ? 3 : 4;
    uint32_t codepoint = count == 1 ? bytes[0] : bytes[0] & (0x3f >> (count - 1));
    for (int index = 1; index < count; index++) {
        if ((bytes[index] & 0xc0) != 0x80) {
            *text += 1;
            return bytes[0];
        }
        codepoint = codepoint << 6 | (bytes[index] & 0x3f);
    }
    *text += count;
    return codepoint;
}

int popup_put(popup *popup, int column, int row, const char *text, uint32_t style) {
    if (row < 0 || row >= popup->rows)
        return column;
    while (*text && column < popup->columns) {
        uint32_t codepoint = utf8_next(&text);
        if (column >= 0)
            cell_put(popup, column + 1, row + 1, codepoint, style);
        column++;
    }
    return column;
}

void popup_fill(popup *popup, int column, int row, int width, uint32_t codepoint, uint32_t style) {
    for (int index = column; index < column + width && index < popup->columns; index++)
        if (index >= 0 && row >= 0 && row < popup->rows)
            cell_put(popup, index + 1, row + 1, codepoint, style);
}

int popup_text_width(const char *text) {
    int width = 0;
    while (*text) {
        utf8_next(&text);
        width++;
    }
    return width;
}

void popup_run(const char *command) {
    pid_t child = fork();
    if (child == 0) {
        setsid();
        if (fork() == 0) {
            execl("/bin/sh", "sh", "-c", command, (char *)NULL);
            _exit(127);
        }
        _exit(0);
    }
    if (child > 0)
        waitpid(child, NULL, 0);
}
