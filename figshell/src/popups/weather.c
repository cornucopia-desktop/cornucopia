// The weather, under its bar piece: kippsrv's weather/now over the three days of weather/day/*.
// Escape or Return closes it; there is nothing to press.
//     sc2 figshell-weather SOCKET
#include <stdio.h>
#include <time.h>

#include "popup.h"

enum { COLUMNS = 42, ROWS = 8, DAYS = 3 };

// Monday, from the day's YYYY-MM-DD; noon, so a clock change either side of it is still that day.
static void weekday_name(const char *date, char *name, size_t size) {
    struct tm fields = {.tm_hour = 12, .tm_isdst = -1};
    if (sscanf(date, "%d-%d-%d", &fields.tm_year, &fields.tm_mon, &fields.tm_mday) != 3) {
        snprintf(name, size, "%s", date);
        return;
    }
    fields.tm_year -= 1900;
    fields.tm_mon -= 1;
    mktime(&fields);
    strftime(name, size, "%A", &fields);
}

static void now_draw(popup *popup, const struct kipp_message *now) {
    const char *words = popup_field(now, "words");
    char temperature[16], line[COLUMNS * 4];
    popup_put(popup, 1, 0, popup_field(now, "place"), STYLE_HEAD);
    popup_put(popup, COLUMNS - popup_text_width(words) - 1, 0, words, STYLE_DIM);

    snprintf(temperature, sizeof temperature, "%s°%s", popup_field(now, "temp"), popup_field(now, "degrees"));
    popup_put(popup, 1, 2, popup_field(now, "glyph"), STYLE_SELECTED);
    int after = popup_put(popup, 4, 2, temperature, STYLE_TEXT);
    snprintf(line, sizeof line, "feels %s°", popup_field(now, "feels"));
    popup_put(popup, after + 2, 2, line, STYLE_DIM);
    snprintf(line, sizeof line, "wind %s %s · humidity %s%%", popup_field(now, "wind"), popup_field(now, "speed"),
             popup_field(now, "humidity"));
    popup_put(popup, 1, 3, line, STYLE_DIM);
}

static void day_draw(popup *popup, const struct kipp_message *day, int row) {
    char name[32], high[16], low[16];
    weekday_name(popup_field(day, "date"), name, sizeof name);
    snprintf(high, sizeof high, "%s°", popup_field(day, "high"));
    snprintf(low, sizeof low, "%s°", popup_field(day, "low"));
    popup_put(popup, 1, row, name, STYLE_TEXT);
    popup_put(popup, COLUMNS - 12, row, popup_field(day, "glyph"), STYLE_SELECTED);
    popup_put(popup, COLUMNS - popup_text_width(high) - popup_text_width(low) - 4, row, high, STYLE_TEXT);
    popup_put(popup, COLUMNS - popup_text_width(low) - 1, row, low, STYLE_DIM);
}

int main(int argc, char **argv) {
    popup popup;
    const char *const patterns[] = {"weather/*"};
    if (!popup_open(&popup, argc, argv, patterns, 1))
        return 1;
    popup_place(&popup, SC2_POSITION_TOP, COLUMNS, ROWS);
    while (popup_tick(&popup)) {
        for (uint32_t codepoint; popup_typed(&popup, &codepoint);) {
            if (codepoint == CODEPOINT_ESCAPE || codepoint == CODEPOINT_RETURN) {
                popup_close(&popup);
                return 0;
            }
        }
        const struct kipp_message *now = popup_fact(&popup, "weather/now");
        if (!now) {
            popup_put(&popup, 1, 0, "Weather", STYLE_HEAD);
            popup_put(&popup, 1, 2, "Nothing yet", STYLE_DIM);
            continue;
        }
        now_draw(&popup, now);
        popup_fill(&popup, 0, 4, COLUMNS, 0x2500, STYLE_DIM);
        for (int day = 1; day <= DAYS; day++) {
            char topic[32];
            snprintf(topic, sizeof topic, "weather/day/%d", day);
            const struct kipp_message *fact = popup_fact(&popup, topic);
            if (fact)
                day_draw(&popup, fact, 4 + day);
        }
    }
    return 0;
}
