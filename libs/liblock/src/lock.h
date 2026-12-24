// liblock: a lock screen without its drawing. It holds the typed password, checks it with PAM, and says
// what to show; the program that links it feeds it keys and draws the lines. No heap, no display code.
// (hole sc2-lock :tags (distro post-release-feature) :sev gap) oranger's own lock is the only one on liblock; a standalone sc2 app needs a lock surface kind in sc2 and an Odin binding here.
#ifndef LOCK_H
#define LOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <time.h>

enum { LOCK_PASSWORD_CAPACITY = 256 };
// The screen in cells, and the row each line of a lock_view takes.
enum { LOCK_COLUMNS = 32, LOCK_ROWS = 6 };
enum { LOCK_ROW_CLOCK = 0, LOCK_ROW_DATE = 1, LOCK_ROW_FIELD = 3, LOCK_ROW_MESSAGE = 5 };
enum { LOCK_FIELD_COLUMNS = LOCK_COLUMNS - 2 };

typedef enum { LOCK_TYPING, LOCK_CHECKING, LOCK_WRONG, LOCK_FAILED } lock_stage;

typedef struct {
    char       password[LOCK_PASSWORD_CAPACITY];  // UTF-8, no end byte
    size_t     length;
    lock_stage stage;
    int        answer;  // while LOCK_CHECKING, readable once the answer is in; else -1
} lock_state;

typedef struct {
    char clock[8], date[32], message[LOCK_COLUMNS + 1];
    char typed[LOCK_FIELD_COLUMNS * 3 + 1];  // a dot for each character
} lock_view;

// The password check runs as the program's own binary with one argument, so a PAM module that crashes
// takes only that process. Call this first in main: true when this is that process, which then exits
// with status.
bool lock_check_ran(int count, char *const arguments[], int *status);

void lock_begin(lock_state *lock);
// Forgets the password and any check under way.
void lock_end(lock_state *lock);
// A key's character as xkbcommon gives it: Enter checks, Backspace erases one, Escape and Ctrl+U all.
void lock_type(lock_state *lock, uint32_t character);
// Only while LOCK_CHECKING, once answer is readable. True when the password was right.
bool lock_answered(lock_state *lock);
// What to show at now. Bytes past each text are 0, so two views compare with memcmp.
lock_view lock_look(const lock_state *lock, time_t now);

#endif
