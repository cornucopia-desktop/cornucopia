// (hole memory-map) this part not mapped yet.
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <lauxlib.h>

#include "pearline.h"

enum { PROBLEM_CAPACITY = 256 };

static const char SHORTHANDS[] = "pearline.shorthands";  // the registry's table of %name functions
static const char STARTER[] = "pearline.starter";        // the registry's function that makes a line's function
static const char OVERLAY[] = "pearline.overlay";        // the registry's table of overlay.lua's functions

static const char RUNNER[] = {
#embed "runner.lua"
};

static const char OVERLAY_CHUNK[] = {
#embed "overlay.lua"
};

static const char *const SPELLINGS[] = {
    [PEARLINE_AND] = "&&", [PEARLINE_OR] = "||", [PEARLINE_ALWAYS] = ";", [PEARLINE_PIPE] = "|"};

// The runner's names for kinds and operators.
static const char *const KIND_NAMES[] = {[PEARLINE_OP_STEP] = "op", [PEARLINE_PIECE] = "piece"};
static const char *const OPENER_NAMES[] = {
    [PEARLINE_START] = "start", [PEARLINE_AND] = "and", [PEARLINE_OR] = "or", [PEARLINE_ALWAYS] = "always",
    [PEARLINE_PIPE] = "pipe"};

// The line, then its steps, spans, shorthands, plain bytes and text, in one allocation.
typedef struct {
    pearline_line  line;
    char           problem[PROBLEM_CAPACITY];
    pearline_word *shorthands;  // the line's, in order; a step's are a run of them
    uint32_t       shorthand_count;
} Held;

typedef struct {
    size_t   start, end;
    int32_t  kind, opener;
    uint32_t first_shorthand, shorthand_count;
} Span;

static bool problem_set(Held *held, const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(held->problem, PROBLEM_CAPACITY, format, arguments);
    va_end(arguments);
    held->line.runs = false;
    held->line.problem = held->problem;
    return false;
}

static bool name_character(char character) {
    return (character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z') ||
           (character >= '0' && character <= '9') || character == '_';
}

static bool blank(char character) {
    return character == ' ' || character == '\t';
}

// Where the quote opened at open closes, one past its partner; 0 when it never does.
static size_t quote_end(const char *text, size_t length, size_t open, bool escapes) {
    for (size_t at = open + 1; at < length; at++) {
        if (escapes && text[at] == '\\')
            at++;
        else if (text[at] == text[open])
            return at + 1;
    }
    return 0;
}

// plain[at]: the byte is bash's own, outside quotes, escapes, `...`, $(...), ${...} and ( ).
// A comment ends the line, so length is cut there.
static bool plain_fill(Held *held, const char *text, size_t *length, bool *plain) {
    size_t depth = 0, brace = 0;
    bool   tick = false;
    for (size_t at = 0; at < *length;) {
        char   character = text[at];
        char   following = at + 1 < *length ? text[at + 1] : 0;
        bool   top = depth == 0 && brace == 0 && !tick;
        size_t next = at + 1;
        if (character == '\'' || character == '"' || (character == '$' && following == '\'')) {
            size_t open = character == '$' ? at + 1 : at;
            next = quote_end(text, *length, open, text[open] == '"' || character == '$');
            if (!next)
                return problem_set(held, "a %c is never closed", text[open]);
            top = false;
        } else if (character == '\\') {
            next = following ? at + 2 : at + 1;
            top = false;
        } else if (character == '#' && top &&
                   (at == 0 || (plain[at - 1] && (blank(text[at - 1]) || strchr(";|&", text[at - 1]))))) {
            *length = at;
            break;
        } else if (character == '$' && (following == '(' || following == '{')) {
            *(following == '(' ? &depth : &brace) += 1;
            next = at + 2;
            top = false;
        } else if (character == '(') {
            depth++;
            top = false;
        } else if (character == ')' && depth) {
            depth--;
        } else if (character == '}' && brace) {
            brace--;
        } else if (character == '`') {
            tick = !tick;
            top = false;
        }
        memset(plain + at, top, next - at);
        at = next;
    }
    if (depth)
        return problem_set(held, "a ( is never closed");
    if (brace)
        return problem_set(held, "a ${ is never closed");
    if (tick)
        return problem_set(held, "a ` is never closed");
    return true;
}

// The bytes of the operator at at, 0 when none is; |& is bash's, inside a step.
static size_t operator_at(const char *text, size_t length, const bool *plain, size_t at, int32_t *opener) {
    char following = at + 1 < length && plain[at + 1] ? text[at + 1] : 0;
    if (!plain[at])
        return 0;
    if (text[at] == '&' && following == '&')
        return *opener = PEARLINE_AND, 2;
    if (text[at] == '|' && following == '|')
        return *opener = PEARLINE_OR, 2;
    if (text[at] == ';')
        return *opener = PEARLINE_ALWAYS, 1;
    if (text[at] == '|' && following != '&')
        return *opener = PEARLINE_PIPE, 1;
    return 0;
}

static bool word_end(const char *text, const bool *plain, size_t at) {
    return plain[at] && (blank(text[at]) || strchr("<>&", text[at]));
}

static bool all_plain(const bool *plain, size_t start, size_t end) {
    for (size_t at = start; at < end; at++)
        if (!plain[at])
            return false;
    return true;
}

// Whether the table on top of the stack holds a function at the name. Pops the table.
static bool function_at(lua_State *state, const char *name, size_t length) {
    if (!lua_istable(state, -1)) {
        lua_pop(state, 1);
        return false;
    }
    lua_pushlstring(state, name, length);
    bool found = lua_rawget(state, -2) == LUA_TFUNCTION;
    lua_pop(state, 2);
    return found;
}

static bool op_named(lua_State *state, const char *text, const bool *plain, Span span, size_t *name_end) {
    *name_end = span.start;
    while (*name_end < span.end && !word_end(text, plain, *name_end))
        ++*name_end;
    if (*name_end == span.start || !all_plain(plain, span.start, *name_end))
        return false;
    lua_getglobal(state, "pearline");
    return function_at(state, text + span.start, *name_end - span.start);
}

static bool op_step_check(Held *held, const char *text, const bool *plain, Span span, size_t name_end) {
    int         name_length = (int)(name_end - span.start);
    const char *name = text + span.start;
    for (size_t at = name_end; at < span.end; at++) {
        if (plain[at] && (text[at] == '<' || text[at] == '>'))
            return problem_set(held, "%.*s is an op and takes no redirections", name_length, name);
        if (plain[at] && text[at] == '&' && plain[at - 1] && text[at - 1] == '|')
            return problem_set(held, "%.*s is an op and has no stderr for |&", name_length, name);
        if (plain[at] && text[at] == '&')
            return problem_set(held, "%.*s is an op and does not run in the background", name_length, name);
    }
    return true;
}

static bool shorthands_check(lua_State *state, Held *held, const char *text, const bool *plain, Span *span) {
    span->first_shorthand = held->shorthand_count;
    for (size_t start = span->start; start < span->end; start++) {
        if (word_end(text, plain, start) || (start > span->start && !word_end(text, plain, start - 1)))
            continue;
        size_t end = start;
        while (end < span->end && !word_end(text, plain, end))
            end++;
        bool shorthand = text[start] == '%' && end - start > 1 && all_plain(plain, start, end);
        for (size_t at = start + 1; shorthand && at < end; at++)
            shorthand = name_character(text[at]);
        if (!shorthand)
            continue;
        luaL_getsubtable(state, LUA_REGISTRYINDEX, SHORTHANDS);
        if (!function_at(state, text + start + 1, end - start - 1))
            return problem_set(held, "%.*s is no shorthand", (int)(end - start), text + start);
        held->shorthands[held->shorthand_count++] = (pearline_word){(uint32_t)start, (uint32_t)(end - start)};
    }
    span->shorthand_count = held->shorthand_count - span->first_shorthand;
    return true;
}

static bool span_read(lua_State *state, Held *held, const char *text, const bool *plain, Span *span) {
    size_t name_end;
    span->kind = op_named(state, text, plain, *span, &name_end) ? PEARLINE_OP_STEP : PEARLINE_PIECE;
    if (span->kind == PEARLINE_OP_STEP && !op_step_check(held, text, plain, *span, name_end))
        return false;
    return shorthands_check(state, held, text, plain, span);
}

// Splits at operators, then joins shell steps next to each other into pieces.
static void steps_read(lua_State *state, Held *held, char *text, size_t length, const bool *plain, Span *spans) {
    size_t  count = 0, start = 0;
    int32_t opener = PEARLINE_START;
    for (size_t at = 0; at <= length;) {
        int32_t next_opener = PEARLINE_START;
        size_t  size = at < length ? operator_at(text, length, plain, at, &next_opener) : 1;
        if (!size) {
            at++;
            continue;
        }
        Span span = {.start = start, .end = at, .opener = opener};
        while (span.start < span.end && blank(text[span.start]))
            span.start++;
        while (span.end > span.start && blank(text[span.end - 1]))
            span.end--;
        bool last = at == length;
        if (span.start == span.end && !(last && (opener == PEARLINE_START || opener == PEARLINE_ALWAYS))) {
            if (opener == PEARLINE_START)
                problem_set(held, "nothing before %s", SPELLINGS[next_opener]);
            else
                problem_set(held, "nothing after %s", SPELLINGS[opener]);
            return;
        }
        if (span.start < span.end) {
            if (!span_read(state, held, text, plain, &span))
                return;
            Span *before = count ? &spans[count - 1] : nullptr;
            if (before && span.kind == PEARLINE_PIECE && before->kind == PEARLINE_PIECE) {
                before->end = span.end;
                before->shorthand_count += span.shorthand_count;
            } else {
                spans[count++] = span;
            }
        }
        start = at += size;
        opener = next_opener;
    }
    for (size_t index = 0; index < count; index++) {
        Span           span = spans[index];
        pearline_word *shorthands = held->shorthands + span.first_shorthand;
        for (uint32_t shorthand = 0; shorthand < span.shorthand_count; shorthand++)
            shorthands[shorthand].start -= (uint32_t)span.start;
        text[span.end] = 0;
        held->line.steps[index] =
            (pearline_step){span.kind, span.opener, text + span.start, span.shorthand_count, shorthands};
    }
    held->line.step_count = (uint32_t)count;
}

pearline_line *pearline_read(lua_State *state, const char *text) {
    size_t length = strlen(text);
    Held  *held =
        malloc(sizeof(Held) + (length + 1) * (sizeof(pearline_step) + sizeof(Span) + sizeof(pearline_word) + 2));
    if (!held)
        return nullptr;
    pearline_step *steps = (pearline_step *)(held + 1);
    Span          *spans = (Span *)(steps + length + 1);
    pearline_word *shorthands = (pearline_word *)(spans + length + 1);
    bool          *plain = (bool *)(shorthands + length + 1);
    char          *copy = (char *)(plain + length + 1);
    memcpy(copy, text, length + 1);
    *held = (Held){.line = {.runs = true, .steps = steps}, .shorthands = shorthands};
    if (plain_fill(held, copy, &length, plain))
        steps_read(state, held, copy, length, plain, spans);
    return &held->line;
}

void pearline_close(pearline_line *line) {
    free(line);
}

// defshorthand(name, function): %name gives the function's value.
static int shorthand_define(lua_State *state) {
    size_t      length;
    const char *name = luaL_checklstring(state, 1, &length);
    luaL_checktype(state, 2, LUA_TFUNCTION);
    bool named = length > 0;
    for (size_t at = 0; named && at < length; at++)
        named = name_character(name[at]);
    if (!named)
        return luaL_error(state, "defshorthand: \"%s\" is not letters, digits and _", name);
    luaL_getsubtable(state, LUA_REGISTRYINDEX, SHORTHANDS);
    lua_pushvalue(state, 1);
    lua_pushvalue(state, 2);
    lua_rawset(state, -3);
    return 0;
}

// A step's text as the runner's parts: text, and {shorthand = name} for each %name.
static void parts_push(lua_State *state, const pearline_step *step) {
    lua_createtable(state, (int)step->shorthand_count * 2 + 1, 0);
    int      count = 0;
    uint32_t at = 0;
    for (uint32_t index = 0; index < step->shorthand_count; index++) {
        pearline_word shorthand = step->shorthands[index];
        if (shorthand.start > at) {
            lua_pushlstring(state, step->text + at, shorthand.start - at);
            lua_rawseti(state, -2, ++count);
        }
        lua_createtable(state, 0, 1);
        lua_pushlstring(state, step->text + shorthand.start + 1, shorthand.length - 1);
        lua_setfield(state, -2, "shorthand");
        lua_rawseti(state, -2, ++count);
        at = shorthand.start + shorthand.length;
    }
    if (step->text[at]) {
        lua_pushstring(state, step->text + at);
        lua_rawseti(state, -2, ++count);
    }
}

// read(text): the line's steps as {kind, opener, parts}; a problem is an error.
static int line_read(lua_State *state) {
    pearline_line *line = pearline_read(state, luaL_checkstring(state, 1));
    if (!line)
        return luaL_error(state, "no memory to read the line");
    if (!line->runs) {
        lua_pushstring(state, line->problem);
        pearline_close(line);
        return lua_error(state);
    }
    lua_createtable(state, (int)line->step_count, 0);
    for (uint32_t index = 0; index < line->step_count; index++) {
        const pearline_step *step = &line->steps[index];
        lua_createtable(state, 0, 3);
        lua_pushstring(state, KIND_NAMES[step->kind]);
        lua_setfield(state, -2, "kind");
        lua_pushstring(state, OPENER_NAMES[step->opener]);
        lua_setfield(state, -2, "opener");
        parts_push(state, step);
        lua_setfield(state, -2, "parts");
        lua_rawseti(state, -2, (int)index + 1);
    }
    pearline_close(line);
    return 1;
}

void pearline_open(lua_State *state, const pearline_host *host) {
    lua_newtable(state);
    lua_setglobal(state, "pearline");
    lua_register(state, "defshorthand", shorthand_define);
    luaL_loadbufferx(state, RUNNER, sizeof RUNNER, "=pearline runner", "t");
    lua_pushcfunction(state, line_read);
    luaL_getsubtable(state, LUA_REGISTRYINDEX, SHORTHANDS);
    lua_pushcfunction(state, host->piece_run);
    lua_pushcfunction(state, host->words_expand);
    lua_pushcfunction(state, host->say);
    lua_call(state, 5, 1);
    lua_setfield(state, LUA_REGISTRYINDEX, STARTER);
    luaL_loadbufferx(state, OVERLAY_CHUNK, sizeof OVERLAY_CHUNK, "=pearline overlay", "t");
    luaL_getsubtable(state, LUA_REGISTRYINDEX, SHORTHANDS);
    lua_pushcfunction(state, host->file_replace);
    lua_call(state, 2, 1);
    lua_setfield(state, LUA_REGISTRYINDEX, OVERLAY);
}

lua_State *pearline_start(lua_State *state, const char *text) {
    lua_State *line = lua_newthread(state);
    lua_getfield(state, LUA_REGISTRYINDEX, STARTER);
    lua_pushstring(state, text);
    lua_call(state, 1, 1);
    lua_xmove(state, line, 1);
    return line;
}

void pearline_shorthands_push(lua_State *state) {
    luaL_getsubtable(state, LUA_REGISTRYINDEX, SHORTHANDS);
}

// Calls overlay.lua's function name with the arguments on top of the stack. False with the problem
// pushed.
static bool overlay_call(lua_State *state, const char *name, int arguments, int results) {
    lua_getfield(state, LUA_REGISTRYINDEX, OVERLAY);
    lua_getfield(state, -1, name);
    lua_remove(state, -2);
    lua_rotate(state, -arguments - 1, 1);
    return lua_pcall(state, arguments, results, 0) == LUA_OK;
}

bool pearline_ship(lua_State *state, const char *text, const char *name) {
    lua_pushstring(state, text);
    lua_pushstring(state, name);
    return overlay_call(state, "ship", 2, 0);
}

void pearline_user_load(lua_State *state, const char *path) {
    lua_pushstring(state, path);
    if (!overlay_call(state, "user_load", 1, 1)) {
        lua_createtable(state, 1, 0);
        lua_rotate(state, -2, 1);
        lua_rawseti(state, -2, 1);
    }
}

bool pearline_user_broken_push(lua_State *state) {
    if (!overlay_call(state, "user_broken", 0, 1) || !lua_isnil(state, -1))
        return true;
    lua_pop(state, 1);
    return false;
}

bool pearline_overlay_push(lua_State *state) {
    return overlay_call(state, "overlay", 0, 1);
}

bool pearline_overlay_save(lua_State *state, const char *text) {
    lua_pushstring(state, text);
    return overlay_call(state, "save", 1, 0);
}

bool pearline_overlay_toggle(lua_State *state, const char *text, int32_t line) {
    lua_pushstring(state, text);
    lua_pushinteger(state, line);
    return overlay_call(state, "toggle", 2, 0);
}
