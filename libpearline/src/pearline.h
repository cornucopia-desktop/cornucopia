// libpearline: bash lines with Lua ops and %shorthands, as ../README.md says. The host owns the
// Lua 5.4 state; pearline_open puts the ops table and defshorthand in it, and pearline_read
// splits a line into op steps and pieces, or says why it does not run.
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

typedef struct pearline_step pearline_step;
struct pearline_step {
    int32_t     kind;
    int32_t     opener;  // the operator before it
    const char *text;    // \0 ended; a piece is its shell steps with the operators between them as written
};

typedef struct pearline_line pearline_line;
struct pearline_line {
    bool           runs;     // false when a problem stops it before anything runs
    const char    *problem;  // why, when it does not run
    uint32_t       length;
    pearline_step *steps;
};

void           pearline_open(lua_State *state);
pearline_line *pearline_read(lua_State *state, const char *text);  // 0 only when out of memory
void           pearline_close(pearline_line *line);

#ifdef __cplusplus
}
#endif

#endif
