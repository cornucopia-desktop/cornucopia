// An sc2 panel on the left edge, 4 columns asked, that writes its columns once they change, and
// "click" for each left press, to a file, one a line.
// Usage: sc2 side FILE APP_ID
#include <stdio.h>
#include <string.h>

#include "sc2.h"

int main(int argc, char **argv) {
    sc2_screen *screen = sc2_open();
    FILE *written = argc > 2 ? fopen(argv[1], "w") : NULL;
    if (!screen || !written)
        return 1;
    screen->surface_kind = SC2_SURFACE_PANEL;
    screen->surface_position = SC2_POSITION_LEFT;
    screen->surface_columns = 4;
    snprintf(screen->app_id, sizeof screen->app_id, "%s", argv[2]);
    int columns = 0, presses = 0;
    while (sc2_tick(screen)) {
        if (screen->columns != columns) {
            columns = screen->columns;
            fprintf(written, "%d\n", columns);
        }
        for (; presses < (screen->mouse_transitions[SC2_MOUSE_LEFT] + 1) / 2; presses++)
            fprintf(written, "click\n");
        fflush(written);
        int rows = screen->rows;
        screen->styles[0] = (sc2_style){.foreground = screen->host_palette[5], .background = screen->host_palette[0]};
        screen->nodes[0] = (sc2_node){.kind = SC2_NODE_CELLS, .columns = columns, .rows = rows,
                                      .content_width = columns, .content_height = rows};
        for (int index = 0; index < columns * rows; index++)
            screen->cells[index] = (sc2_cell)' ' << SC2_CELL_CODEPOINT_SHIFT;
    }
    sc2_close(screen);
    return 0;
}
