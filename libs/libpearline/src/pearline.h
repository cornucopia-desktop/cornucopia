// libpearline: bash lines with Lua ops and %shorthands, as ../README.md says. The host owns the
// Lua 5.4 state; pearline_open puts the ops table, defshorthand, line_input and line_piped in it.
// pearline_start makes a line's coroutine, which the host resumes until it ends.
#ifndef PEARLINE_H
#define PEARLINE_H

#include <stdbool.h>
#include <stdint.h>

#include <lua.h>

#ifdef __cplusplus
extern "C" {
#endif

// What runs a step: the line's start, &&, ||, ; or |.
enum { PEARLINE_START, PEARLINE_AND, PEARLINE_OR, PEARLINE_ALWAYS, PEARLINE_PIPE };

enum { PEARLINE_OP_STEP, PEARLINE_PIECE };

typedef struct pearline_word pearline_word;
struct pearline_word {
    uint32_t start, length;  // in its step's text
};

typedef struct pearline_step pearline_step;
struct pearline_step {
    int32_t        kind;
    int32_t        opener;  // the operator before it
    const char    *text;    // \0 ended; a piece is its shell steps with the operators between them as written
    uint32_t       shorthand_count;
    pearline_word *shorthands;  // its %name words, % included
};

typedef struct pearline_line pearline_line;
struct pearline_line {
    bool           runs;     // false when a problem stops it before anything runs
    const char    *problem;  // why, when it does not run
    uint32_t       step_count;
    pearline_step *steps;
};

// Each is called on a line's coroutine. piece_run and words_expand yield, and the host resumes
// the coroutine with their results when bash ends.
typedef struct pearline_host pearline_host;
struct pearline_host {
    lua_CFunction piece_run;     // (text, input): runs text in its own bash, input on stdin; gives output, exit status
    lua_CFunction words_expand;  // (text): gives a list of the words bash makes of text
    lua_CFunction say;           // (text): a problem, for the host's status line
    lua_CFunction file_replace;  // (path, text): text over the file whole; gives true, else nil and the problem
};

void           pearline_open(lua_State *state, const pearline_host *host);
pearline_line *pearline_read(lua_State *state, const char *text);  // 0 only when out of memory
void           pearline_close(pearline_line *line);

// Pushes a new coroutine for text onto state's stack, and gives it. The host resumes it with no
// arguments; its first resume fails with the problem when the line does not run. It ends with
// the last step's output, when that step ran and gave one.
lua_State *pearline_start(lua_State *state, const char *text);

// Pushes the table of shorthands: each %name's function, by name.
void pearline_shorthands_push(lua_State *state);

// The host's shipped Lua and the user's one file, by unit: a function assigned to pearline.NAME,
// with the -- lines right above it. The shipped Lua is never changed.

// Runs the shipped Lua, text, named name in its problems. False with the problem pushed.
bool pearline_ship(lua_State *state, const char *text, const char *name);

// Loads the user's file at path over the shipped Lua, again each time it is called. A user's
// function with a --IGNORE line right after it is skipped, and the shipped one stays. Pushes a
// list of what to tell the user: problems, and the shipped names the file replaces.
void pearline_user_load(lua_State *state, const char *path);

// True with the problem pushed when the user's file cannot be cut into units, so no overlay
// shows: it cannot be read, does not parse, or fails when run.
bool pearline_user_broken_push(lua_State *state);

// Pushes the overlay: the shipped Lua with each of the user's units in place of the shipped one of
// its name, then the user's own. False with the problem pushed.
bool pearline_overlay_push(lua_State *state);

// Writes text, an edited overlay, into the user's file: a unit that differs from the shipped one
// of its name goes there, and one of the user's that text has no more is taken out. Load the
// user's file again after. False with the problem pushed.
bool pearline_overlay_save(lua_State *state, const char *text);

// The unit at line of text, an unedited overlay, goes between the user's and the shipped one, by
// a --IGNORE line in the user's file. Load the user's file again after. False with the problem
// pushed.
bool pearline_overlay_toggle(lua_State *state, const char *text, int32_t line);

#ifdef __cplusplus
}
#endif

#endif
