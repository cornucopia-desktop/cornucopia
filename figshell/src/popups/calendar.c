// The calendar, under the date: a month grid, today lit, and a bar for how much of the year has
// gone. Left and right (or h and l) walk the months, t comes back to today, Escape or Return closes.
//     sc2 figshell-calendar SOCKET
#include <stdio.h>
#include <time.h>

#include "popup.h"

enum { COLUMNS = 23, ROWS = 10, BAR_COLUMNS = 12 };

static const char *const MONTHS[] = {"January", "February", "March", "April", "May", "June", "July",
                                     "August", "September", "October", "November", "December"};
static const char *const DAYS[] = {"Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"};

// Noon, so a clock change either side of it is still the day asked for; mktime carries a month or a
// day out of range into the next.
static struct tm day_fields(int year, int month, int day) {
    struct tm fields = {.tm_year = year - 1900, .tm_mon = month, .tm_mday = day, .tm_hour = 12, .tm_isdst = -1};
    mktime(&fields);
    return fields;
}

static void month_draw(popup *popup, int year, int month, struct tm today) {
    char title[32];
    snprintf(title, sizeof title, "%s %d", MONTHS[month], year);
    popup_put(popup, (COLUMNS - popup_text_width(title)) / 2, 0, title, STYLE_HEAD);
    for (int weekday = 0; weekday < 7; weekday++)
        popup_put(popup, 1 + weekday * 3, 1, DAYS[weekday], STYLE_DIM);
    int lead = (day_fields(year, month, 1).tm_wday + 6) % 7;  // Monday at 0
    int days = day_fields(year, month + 1, 0).tm_mday;        // day 0 of the next month is this one's last
    int this_month = year == today.tm_year + 1900 && month == today.tm_mon;
    for (int day = 1; day <= days; day++) {
        int place = lead + day - 1;
        char number[4];
        snprintf(number, sizeof number, "%2d", day);
        popup_put(popup, 1 + place % 7 * 3, 2 + place / 7, number,
                  this_month && day == today.tm_mday ? STYLE_SELECTED : STYLE_TEXT);
    }
}

// Whole days gone over the days in the year: 1 January is 0%, 31 December 100%.
static void year_draw(popup *popup, struct tm today) {
    double gone = (double)today.tm_yday / day_fields(today.tm_year + 1900, 11, 31).tm_yday;
    char year[8], percent[8];
    snprintf(year, sizeof year, "%d", today.tm_year + 1900);
    snprintf(percent, sizeof percent, "%d%%", (int)(gone * 100 + 0.5));
    int filled = (int)(gone * BAR_COLUMNS + 0.5);
    popup_put(popup, 1, ROWS - 1, year, STYLE_DIM);
    popup_fill(popup, 6, ROWS - 1, filled, 0x2501, STYLE_HEAD);
    popup_fill(popup, 6 + filled, ROWS - 1, BAR_COLUMNS - filled, 0x2501, STYLE_TROUGH);
    popup_put(popup, COLUMNS - popup_text_width(percent) - 1, ROWS - 1, percent, STYLE_DIM);
}

int main(int argc, char **argv) {
    popup popup;
    if (!popup_open(&popup, argc, argv, NULL, 0))
        return 1;
    popup_place(&popup, SC2_POSITION_TOP, COLUMNS, ROWS);
    time_t now = time(NULL);
    struct tm today = *localtime(&now);
    int year = today.tm_year + 1900, month = today.tm_mon;
    while (popup_tick(&popup)) {
        int step = popup_pressed(&popup, SCANCODE_RIGHT) - popup_pressed(&popup, SCANCODE_LEFT);
        for (uint32_t codepoint; popup_typed(&popup, &codepoint);) {
            if (codepoint == CODEPOINT_ESCAPE || codepoint == CODEPOINT_RETURN) {
                popup_close(&popup);
                return 0;
            }
            step += (codepoint == 'l') - (codepoint == 'h');
            if (codepoint == 't') {
                year = today.tm_year + 1900;
                month = today.tm_mon;
            }
        }
        struct tm shown = day_fields(year, month + step, 1);
        year = shown.tm_year + 1900;
        month = shown.tm_mon;
        month_draw(&popup, year, month, today);
        year_draw(&popup, today);
    }
    return 0;
}
