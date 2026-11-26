// What has arrived: kippbus's notif/<id> facts, newest last, the selected one's body under the
// list. Opening it marks all read. Typing filters on the summary and the app, Up and Down move,
// Return runs the notification's exec= and dismisses it, Delete dismisses, Escape closes.
//     sc2host figbar-notifications SOCKET
#include <stdlib.h>
#include <string.h>

#include "popup.h"

enum { COLUMNS = 52, LIST = 10, BODY = 4, ROWS = 1 + LIST + 1 + BODY + 1, FILTER_CAPACITY = 256 };

static const char *field(const struct kipp_message *fact, const char *key) {
    const char *value = kipp_value(fact, key);
    return value ? value : "";
}

static int notification_id(const struct kipp_message *fact) {
    return atoi(fact->topic + strlen("notif/"));
}

static int by_id(const void *first, const void *second) {
    return notification_id(*(const struct kipp_message *const *)first) - notification_id(*(const struct kipp_message *const *)second);
}

// The notifications the filter lets through, oldest first.
static int shown_list(popup *popup, const char *filter, const struct kipp_message **shown) {
    int count = 0;
    for (int index = 0; index < popup->fact_count; index++) {
        const struct kipp_message *fact = &popup->facts[index];
        if (strncmp(fact->topic, "notif/", strlen("notif/")) != 0)
            continue;
        if (*filter && !strcasestr(field(fact, "summary"), filter) && !strcasestr(field(fact, "app"), filter))
            continue;
        shown[count++] = fact;
    }
    qsort(shown, (size_t)count, sizeof *shown, by_id);
    return count;
}

// Up to lines rows of width cells from row, broken at a space where one is in the second half.
static void wrap_draw(popup *popup, int row, const char *text, int lines, int width) {
    char line[COLUMNS * 4 + 1];
    for (int drawn = 0; *text && drawn < lines; drawn++) {
        int cut = 0, cells = 0, space = 0;
        while (text[cut] && cells < width) {
            if (text[cut] == ' ' && cells > width / 2)
                space = cut;
            cut++;
            while ((text[cut] & 0xc0) == 0x80)
                cut++;
            cells++;
        }
        if (text[cut] && space)
            cut = space;
        memcpy(line, text, (size_t)cut);
        line[cut] = 0;
        popup_put(popup, 1, row + drawn, line, STYLE_TEXT);
        text += cut;
        while (*text == ' ')
            text++;
    }
}

static void row_draw(popup *popup, int row, const struct kipp_message *fact, int selected) {
    const char *app = field(fact, "app");
    int urgent = strcmp(field(fact, "urgency"), "critical") == 0;
    uint32_t style = selected ? STYLE_SELECTED : urgent ? STYLE_URGENT : STYLE_TEXT;
    popup_fill(popup, 0, row, COLUMNS, ' ', style);
    popup_put(popup, 1, row, field(fact, "summary"), style);
    int app_at = COLUMNS - popup_text_width(app) - 1;
    popup_fill(popup, app_at - 1, row, 1, ' ', style);
    popup_put(popup, app_at, row, app, selected ? STYLE_SELECTED : STYLE_DIM);
}

static void filter_type(char *filter, uint32_t codepoint) {
    size_t length = strlen(filter);
    if (codepoint == CODEPOINT_BACKSPACE) {
        while (length > 0 && (filter[--length] & 0xc0) == 0x80)
            ;
        filter[length] = 0;
        return;
    }
    if (codepoint < ' ' || codepoint == CODEPOINT_DELETE || length + 5 > FILTER_CAPACITY)
        return;
    int count = codepoint < 0x80 ? 1 : codepoint < 0x800 ? 2 : codepoint < 0x10000 ? 3 : 4;
    for (int index = count - 1; index > 0; index--, codepoint >>= 6)
        filter[length + index] = (char)(0x80 | (codepoint & 0x3f));
    filter[length] = (char)(count == 1 ? codepoint : (0xf00 >> count & 0xff) | codepoint);
    filter[length + count] = 0;
}

int main(int argc, char **argv) {
    popup popup;
    const char *const patterns[] = {"notif/*"};
    if (!popup_open(&popup, argc, argv, patterns, 1))
        return 1;
    popup_place(&popup, SC2_POSITION_TOP_RIGHT, COLUMNS, ROWS);
    popup_publish(&popup, "notif/request", "action", "read", NULL);
    static const struct kipp_message *shown[POPUP_FACT_CAPACITY];
    char filter[FILTER_CAPACITY] = "";
    int selected = 0, top = 0;
    while (popup_tick(&popup)) {
        int count = shown_list(&popup, filter, shown);
        selected += popup_pressed(&popup, SCANCODE_DOWN) - popup_pressed(&popup, SCANCODE_UP);
        int column, row;
        if (popup_clicked(&popup, &column, &row) && row >= 1 && row <= LIST)
            selected = top + row - 1;
        selected = count == 0 ? 0 : selected < 0 ? 0 : selected >= count ? count - 1 : selected;
        const struct kipp_message *chosen = count > 0 ? shown[selected] : NULL;
        for (uint32_t codepoint; popup_typed(&popup, &codepoint);) {
            if (codepoint == CODEPOINT_ESCAPE)
                return 0;
            if (codepoint == CODEPOINT_RETURN && chosen) {
                if (*field(chosen, "exec"))
                    popup_run(field(chosen, "exec"));
                popup_publish(&popup, "notif/request", "action", "close", "id", chosen->topic + strlen("notif/"), NULL);
                return 0;
            }
            if (codepoint == CODEPOINT_DELETE && chosen)
                popup_publish(&popup, "notif/request", "action", "close", "id", chosen->topic + strlen("notif/"), NULL);
            else
                filter_type(filter, codepoint);
        }

        int after = popup_put(&popup, 1, 0, "Notifications", STYLE_HEAD);
        popup_put(&popup, after + 2, 0, filter, STYLE_TEXT);
        top = selected < top ? selected : selected >= top + LIST ? selected - LIST + 1 : top;
        for (int index = top; index < count && index < top + LIST; index++)
            row_draw(&popup, 1 + index - top, shown[index], index == selected);
        if (count == 0)
            popup_put(&popup, 1, 1, "Nothing waiting", STYLE_DIM);
        popup_fill(&popup, 0, 1 + LIST, COLUMNS, 0x2500, STYLE_DIM);
        if (!chosen)
            continue;
        if (*field(chosen, "body"))
            wrap_draw(&popup, 2 + LIST, field(chosen, "body"), BODY, COLUMNS - 2);
        else
            popup_put(&popup, 1, 2 + LIST, "No body", STYLE_DIM);
        if (*field(chosen, "exec")) {
            int at = popup_put(&popup, 1, ROWS - 1, "Return: ", STYLE_DIM);
            popup_put(&popup, at, ROWS - 1, field(chosen, "exec"), STYLE_DIM);
        }
    }
    return 0;
}
