// A tray item's menu, from kippbus's tray/<item>/menu/<id> facts: the top level, and a level for each
// submenu opened. Up and Down move, Return, Right or a click opens a submenu or runs an entry, Left or
// Escape goes back a level, and Escape at the top closes.
//     sc2 figshell-tray-menu SOCKET ITEM
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "popup.h"

enum { MINIMUM_COLUMNS = 24, MAXIMUM_COLUMNS = 46, MAXIMUM_LIST = 12, DEPTH_CAPACITY = 16, LABEL_CAPACITY = 256 };

typedef struct {
    popup       popup;
    const char *item;
    char        prefix[512];               // tray/<item>/menu/
    char        parents[DEPTH_CAPACITY][64];
    int         depth;
    int         list;                      // rows for entries
} menu;

static const char *entry_id(const menu *menu, const struct kipp_message *fact) {
    return fact->topic + strlen(menu->prefix);
}

// dbusmenu marks a mnemonic with _, and writes __ for one shown.
static void label_text(const char *label, char *text) {
    int length = 0;
    for (; *label && length < LABEL_CAPACITY - 1; label++) {
        if (*label == '_' && label[1] != '_')
            continue;
        if (*label == '_')
            label++;
        text[length++] = *label;
    }
    text[length] = 0;
}

static int by_position(const void *first, const void *second) {
    const struct kipp_message *one = *(const struct kipp_message *const *)first, *other = *(const struct kipp_message *const *)second;
    return atoi(popup_field(one, "position")) - atoi(popup_field(other, "position"));
}

// The entries whose parent is parent, in their order.
static int level_list(menu *menu, const char *parent, const struct kipp_message **entries) {
    int count = 0;
    for (int index = 0; index < menu->popup.fact_count; index++) {
        const struct kipp_message *fact = &menu->popup.facts[index];
        if (strncmp(fact->topic, menu->prefix, strlen(menu->prefix)) == 0 && strcmp(popup_field(fact, "parent"), parent) == 0)
            entries[count++] = fact;
    }
    qsort(entries, (size_t)count, sizeof *entries, by_position);
    return count;
}

static int selectable(const struct kipp_message *fact) {
    return strcmp(popup_field(fact, "kind"), "separator") != 0 && strcmp(popup_field(fact, "enabled"), "1") == 0;
}

// The nearest selectable entry from selected, going by step; selected when there is none.
static int step_to(const struct kipp_message **entries, int count, int selected, int step) {
    for (int index = selected + step; index >= 0 && index < count; index += step)
        if (selectable(entries[index]))
            return index;
    return selected;
}

static void request(menu *menu, const char *action, const char *entry) {
    popup_publish(&menu->popup, "tray/request", "action", action, "item", menu->item, "entry", entry, NULL);
}

// Some applications fill a level only when told it opens.
static void level_open(menu *menu, const char *parent) {
    snprintf(menu->parents[menu->depth++], sizeof menu->parents[0], "%s", parent);
    request(menu, "open", parent);
}

static void entry_draw(menu *menu, int row, const struct kipp_message *fact, int selected) {
    popup *popup = &menu->popup;
    if (strcmp(popup_field(fact, "kind"), "separator") == 0) {
        popup_fill(popup, 0, row, popup->columns, 0x2500, STYLE_DIM);
        return;
    }
    uint32_t style = selected ? STYLE_SELECTED : selectable(fact) ? STYLE_TEXT : STYLE_DIM;
    popup_fill(popup, 0, row, popup->columns, ' ', style);
    const char *toggle = popup_field(fact, "toggle"), *on = popup_field(fact, "state");
    const char *mark = strcmp(toggle, "check") == 0 ? (*on == '1' ? "[x]" : "[ ]")
                     : strcmp(toggle, "radio") == 0 ? (*on == '1' ? "(•)" : "( )") : "   ";
    char label[LABEL_CAPACITY];
    label_text(popup_field(fact, "label"), label);
    int after = popup_put(popup, 1, row, mark, style);
    popup_put(popup, after + 1, row, label, style);
    if (strcmp(popup_field(fact, "submenu"), "1") == 0)
        popup_put(popup, popup->columns - 2, row, "›", style);
}

// As wide as the longest label of any level, and as tall as the longest level, within bounds.
static void menu_size(menu *menu, int *columns) {
    static const struct kipp_message *entries[POPUP_FACT_CAPACITY];
    *columns = MINIMUM_COLUMNS;
    menu->list = level_list(menu, "0", entries);
    for (int index = 0; index < menu->popup.fact_count; index++) {
        const struct kipp_message *fact = &menu->popup.facts[index];
        if (strncmp(fact->topic, menu->prefix, strlen(menu->prefix)) != 0)
            continue;
        char label[LABEL_CAPACITY];
        label_text(popup_field(fact, "label"), label);
        int width = popup_text_width(label) + 8;
        *columns = width > *columns ? width : *columns;
        int count = level_list(menu, entry_id(menu, fact), entries);
        menu->list = count > menu->list ? count : menu->list;
    }
    menu->list = menu->list < 1 ? 1 : menu->list > MAXIMUM_LIST ? MAXIMUM_LIST : menu->list;
    *columns = *columns > MAXIMUM_COLUMNS ? MAXIMUM_COLUMNS : *columns;
}

int main(int argc, char **argv) {
    static menu menu;
    if (argc < 3)
        return 1;
    menu.item = argv[2];
    char item_topic[512], entries_pattern[520];
    snprintf(item_topic, sizeof item_topic, "tray/%s", menu.item);
    snprintf(menu.prefix, sizeof menu.prefix, "tray/%s/menu/", menu.item);
    snprintf(entries_pattern, sizeof entries_pattern, "%s*", menu.prefix);
    const char *const patterns[] = {item_topic, entries_pattern};
    if (!popup_open(&menu.popup, argc, argv, patterns, 2))
        return 1;
    int columns;
    menu_size(&menu, &columns);
    popup_place(&menu.popup, SC2_POSITION_TOP_RIGHT, columns, 2 + menu.list);
    level_open(&menu, "0");
    static const struct kipp_message *entries[POPUP_FACT_CAPACITY];
    int selected = -1, top = 0;
    while (popup_tick(&menu.popup)) {
        popup *popup = &menu.popup;
        int count = level_list(&menu, menu.parents[menu.depth - 1], entries);
        if (selected < 0 || selected >= count || !selectable(entries[selected]))
            selected = step_to(entries, count, -1, +1);
        if (popup_pressed(popup, SCANCODE_DOWN))
            selected = step_to(entries, count, selected, +1);
        if (popup_pressed(popup, SCANCODE_UP))
            selected = step_to(entries, count, selected, -1);
        int column, row, chosen = popup_pressed(popup, SCANCODE_RIGHT), back = popup_pressed(popup, SCANCODE_LEFT);
        if (popup_clicked(popup, &column, &row) && row >= 2 && top + row - 2 < count && selectable(entries[top + row - 2])) {
            selected = top + row - 2;
            chosen = 1;
        }
        for (uint32_t codepoint; popup_typed(popup, &codepoint);) {
            chosen |= codepoint == CODEPOINT_RETURN;
            if (codepoint == CODEPOINT_ESCAPE && menu.depth == 1) {
                popup_close(&menu.popup);
                return 0;
            }
            back |= codepoint == CODEPOINT_ESCAPE;
        }
        if (chosen && selected >= 0 && selected < count) {
            const struct kipp_message *entry = entries[selected];
            if (strcmp(popup_field(entry, "submenu"), "1") != 0) {
                request(&menu, "click", entry_id(&menu, entry));
                popup_close(&menu.popup);
                return 0;
            }
            if (menu.depth < DEPTH_CAPACITY) {
                level_open(&menu, entry_id(&menu, entry));
                selected = -1;
                continue;
            }
        }
        if (back && menu.depth > 1) {
            menu.depth--;
            selected = -1;
            continue;
        }

        const struct kipp_message *item = popup_fact(popup, item_topic);
        popup_put(popup, 1, 0, item && *popup_field(item, "title") ? popup_field(item, "title") : menu.item, STYLE_HEAD);
        popup_fill(popup, 0, 1, popup->columns, 0x2500, STYLE_DIM);
        top = selected < top ? (selected < 0 ? 0 : selected) : selected >= top + menu.list ? selected - menu.list + 1 : top;
        for (int index = top; index < count && index < top + menu.list; index++)
            entry_draw(&menu, 2 + index - top, entries[index], index == selected);
        if (count == 0)
            popup_put(popup, 1, 2, "No menu", STYLE_DIM);
    }
    return 0;
}
