// liblock: a lock screen without its drawing. It holds what is typed, checks the password, and lays the
// screen out; the program that links it feeds it keys and paints the lines, so each one looks the same.
// No heap, no display code.
#ifndef LOCK_H
#define LOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <time.h>

enum { LOCK_PASSWORD_CAPACITY = 256 };
enum { LOCK_COLUMNS = 32, LOCK_ROWS = 9 };  // the panel in cells, centered on the screen
enum { LOCK_BACKGROUND = 0x0, LOCK_FIELD = 0x1 };  // base16 slots
// What a check of the program's own writes to stdout: this byte, and after LOCK_ANSWER_FAILED the reason,
// if it has one. All in one write.
enum { LOCK_ANSWER_RIGHT = 'y', LOCK_ANSWER_WRONG = 'n', LOCK_ANSWER_FAILED = 'e' };
enum { LOCK_REASON_CAPACITY = 256 };

typedef enum { LOCK_TYPING, LOCK_CHECKING, LOCK_WRONG, LOCK_FAILED } lock_stage;

typedef struct {
    const char  *caption;  // null: the screen asks for a user first
    char *const *check;    // null: PAM
    char         user[LOCK_COLUMNS + 1];  // as typed; empty until then
    char         typed[LOCK_PASSWORD_CAPACITY];  // the user or the password, UTF-8, no end byte
    size_t       length;
    lock_stage   stage;
    char         reason[LOCK_REASON_CAPACITY];  // while LOCK_FAILED, what the check said, or empty
    int          answer;  // while LOCK_CHECKING, readable once the answer is in; else -1
} lock_state;

typedef struct {
    char    text[LOCK_COLUMNS * 4 + 1];  // UTF-8, centered in the row
    uint8_t ink;    // a base16 slot
    bool    field;  // the row is filled with LOCK_FIELD
} lock_line;

typedef struct {
    lock_line lines[LOCK_ROWS];
} lock_view;

// The password check runs as the program's own binary with arguments of liblock's, so a PAM module that crashes
// takes only that process. Call this first in main: true when this is that process, which then exits
// with status.
bool lock_check_ran(int count, char *const arguments[], int *status);

// caption says whose password it is, above the field. Null asks for a user, for a login.
// check is the arguments the program's own binary checks with: the password on stdin up to its end, a
// LOCK_ANSWER on stdout. Null asks PAM, about the typed user or else the one that runs the program.
// Both must outlive the lock.
void lock_begin(lock_state *lock, const char *caption, char *const *check);
// Forgets the password and any check under way.
void lock_end(lock_state *lock);
// A key's character as xkbcommon gives it: Enter checks, Backspace erases one, Escape and Ctrl+U all.
// In an empty password field, Backspace and Escape go back to the user.
void lock_type(lock_state *lock, uint32_t character);
// Only while LOCK_CHECKING, once answer is readable. True when the password was right.
bool lock_answered(lock_state *lock);
// What to show at now. Bytes past each text are 0, so two views compare with memcmp.
lock_view lock_look(const lock_state *lock, time_t now);

#endif
