// An sc2 popup, top right, that writes each character it is typed, and "click" for each left press, to a
// file, one a line. close-on-leave asks the host to close it when it loses the keyboard.
// Usage: sc2host popup FILE [close-on-leave]
#include <stdio.h>
#include <string.h>

#include "sc2.h"

int main(int argc, char **argv) {
    sc2_screen *screen = sc2_open();
    FILE *typed = argc > 1 ? fopen(argv[1], "w") : NULL;
    if (!screen || !typed)
        return 1;
    screen->surface_kind = SC2_SURFACE_POPUP;
    screen->surface_position = SC2_POSITION_TOP_RIGHT;
    screen->surface_columns = 20;
    screen->surface_rows = 4;
    screen->surface_close_on_leave = argc > 2 && strcmp(argv[2], "close-on-leave") == 0;
    uint32_t text_read_index = 0;
    int presses = 0;
    while (sc2_tick(screen)) {
        for (; text_read_index != screen->text_write_index; text_read_index++)
            fprintf(typed, "%c\n", (char)screen->text[text_read_index % SC2_TEXT_CAPACITY]);
        for (; presses < (screen->mouse_transitions[SC2_MOUSE_LEFT] + 1) / 2; presses++)
            fprintf(typed, "click\n");
        fflush(typed);
        int columns = screen->columns, rows = screen->rows;
        screen->styles[0] = (sc2_style){.foreground = screen->host_palette[5], .background = screen->host_palette[0]};
        screen->nodes[0] = (sc2_node){.kind = SC2_NODE_CELLS, .columns = columns, .rows = rows,
                                      .content_width = columns, .content_height = rows};
        for (int index = 0; index < columns * rows; index++)
            screen->cells[index] = (sc2_cell)' ' << SC2_CELL_CODEPOINT_SHIFT;
    }
    sc2_close(screen);
    return 0;
}
