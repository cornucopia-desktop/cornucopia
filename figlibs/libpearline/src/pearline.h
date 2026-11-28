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
};

void           pearline_open(lua_State *state, const pearline_host *host);
pearline_line *pearline_read(lua_State *state, const char *text);  // 0 only when out of memory
void           pearline_close(pearline_line *line);

// Pushes a new coroutine for text onto state's stack, and gives it. The host resumes it with no
// arguments; its first resume fails with the problem when the line does not run. It ends with
// the last step's output, when that step ran and gave one.
lua_State *pearline_start(lua_State *state, const char *text);

#ifdef __cplusplus
}
#endif

#endif
