#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "forms.h"

enum { FROM_DEPTH = 4, PROBLEM_CAPACITY = 512, BLOCK_CAPACITY = 16384 };

typedef struct Block Block;
struct Block {
    Block      *next;
    size_t      used, capacity;
    max_align_t bytes[];
};

typedef struct Source Source;
struct Source {
    Source     *next;
    const char *path;
    forms_value all;
    bool        missing;  // no file at path: no forms, and no problem
};

struct forms_file {
    Block  *blocks;
    Source *sources;  // the file first, then each one from read
    char    problem[PROBLEM_CAPACITY];
};

typedef struct {
    forms_file *file;
    const char *path;
    const char *at, *end;
    int32_t     line;
} Reader;

// Everything a file holds lives in its blocks, freed together on close.
static void *take(forms_file *file, size_t size) {
    size = (size + alignof(max_align_t) - 1) & ~(alignof(max_align_t) - 1);
    Block *block = file->blocks;
    if (!block || block->used + size > block->capacity) {
        size_t capacity = size > BLOCK_CAPACITY ? size : BLOCK_CAPACITY;
        if (!(block = malloc(sizeof(Block) + capacity)))
            return nullptr;
        *block = (Block){.next = file->blocks, .capacity = capacity};
        file->blocks = block;
    }
    void *bytes = (char *)block->bytes + block->used;
    block->used += size;
    return bytes;
}

static char *text_copy(forms_file *file, const char *text, size_t length) {
    char *copy = take(file, length + 1);
    if (copy) {
        memcpy(copy, text, length);
        copy[length] = 0;
    }
    return copy;
}

static void problem_set(forms_file *file, const char *path, int32_t line, const char *format, ...) {
    if (file->problem[0])
        return;
    int written = line ? snprintf(file->problem, PROBLEM_CAPACITY, "%s:%d: ", path, line)
                       : snprintf(file->problem, PROBLEM_CAPACITY, "%s: ", path);
    if (written >= PROBLEM_CAPACITY)
        return;  // the path alone fills it
    if (written < 0)
        written = 0;
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(file->problem + written, PROBLEM_CAPACITY - written, format, arguments);
    va_end(arguments);
}

static void skip(Reader *reader) {
    while (reader->at < reader->end) {
        char character = *reader->at;
        if (character == ';')
            while (reader->at < reader->end && *reader->at != '\n')
                reader->at++;
        else if (character == '\n')
            reader->line++, reader->at++;
        else if (character == ' ' || character == '\t' || character == '\r')
            reader->at++;
        else
            return;
    }
}

static bool problem_at(Reader *reader, int32_t line, const char *message) {
    problem_set(reader->file, reader->path, line, "%s", message);
    return false;
}

static bool value_read(Reader *reader, forms_value *value);

// Items up to the closing ), or to the end of the file when closing is 0.
static bool items_read(Reader *reader, char closing, forms_value *list) {
    int32_t      opened = reader->line;
    forms_value *items = nullptr;
    uint32_t     count = 0, capacity = 0;
    bool         ok = true;
    for (;;) {
        skip(reader);
        if (reader->at >= reader->end) {
            ok = closing ? problem_at(reader, opened, "this ( is never closed") : true;
            break;
        }
        if (*reader->at == closing) {
            reader->at++;
            break;
        }
        if (!closing && *reader->at != '(') {
            ok = problem_at(reader, reader->line, "a form starts with (");
            break;
        }
        if (count == capacity) {
            capacity = capacity ? capacity * 2 : 8;
            forms_value *grown = realloc(items, capacity * sizeof *items);
            if (!grown) {
                ok = problem_at(reader, reader->line, "out of memory");
                break;
            }
            items = grown;
        }
        if (!(ok = value_read(reader, &items[count++])))
            break;
    }
    forms_value *kept = ok && count ? take(reader->file, count * sizeof *items) : nullptr;
    if (ok && count && !kept)
        ok = problem_at(reader, reader->line, "out of memory");
    if (kept)
        memcpy(kept, items, count * sizeof *items);
    free(items);
    *list = (forms_value){.type = FORMS_LIST, .length = kept ? count : 0, .items = kept, .line = opened};
    return ok;
}

static bool text_read(Reader *reader, forms_value *value) {
    int32_t     opened = reader->line;
    const char *start = ++reader->at;
    size_t      length = 0;
    for (; reader->at < reader->end && *reader->at != '"'; reader->at++, length++) {
        reader->at += *reader->at == '\\' && reader->at + 1 < reader->end;
        reader->line += *reader->at == '\n';
    }
    if (reader->at >= reader->end)
        return problem_at(reader, opened, "this \" is never closed");
    reader->at++;
    char *text = take(reader->file, length + 1);
    if (!text)
        return problem_at(reader, opened, "out of memory");
    for (size_t index = 0; index < length; index++, start++) {
        start += *start == '\\';
        text[index] = *start;
    }
    text[length] = 0;
    *value = (forms_value){.type = FORMS_TEXT, .length = length, .text = text, .line = opened};
    return true;
}

static bool value_read(Reader *reader, forms_value *value) {
    switch (*reader->at) {
    case '(':
        reader->at++;
        return items_read(reader, ')', value);
    case ')':
        return problem_at(reader, reader->line, "a ) with no ( before it");
    case '"':
        return text_read(reader, value);
    }
    const char *start = reader->at;
    while (reader->at < reader->end && !strchr(" \t\r\n();\"", *reader->at))
        reader->at++;
    size_t length = reader->at - start;
    char  *text = text_copy(reader->file, start, length);
    if (!text)
        return problem_at(reader, reader->line, "out of memory");
    *value = (forms_value){.type = FORMS_SYMBOL, .length = length, .text = text, .line = reader->line};
    return true;
}

bool forms_path(const char *path, char *expanded, size_t size) {
    static const struct { const char *folder, *variable; } homes[] = {
        {"/.config", "XDG_CONFIG_HOME"},
        {"/.local/share", "XDG_DATA_HOME"},
    };
    const char *base = "", *rest = path;
    if (path[0] != '/') {
        if (path[0] != '~' || path[1] != '/')
            return false;
        base = getenv("HOME");
        rest = path + 1;
        for (size_t index = 0; index < sizeof homes / sizeof homes[0]; index++) {
            const char *home = getenv(homes[index].variable);
            size_t      length = strlen(homes[index].folder);
            if (home && home[0] == '/' && strncmp(rest, homes[index].folder, length) == 0 && rest[length] == '/') {
                base = home;
                rest += length;
            }
        }
        if (!base)
            return false;
    }
    int length = snprintf(expanded, size, "%s%s", base, rest);
    return length >= 0 && (size_t)length < size;
}

static char *path_expand(forms_file *file, const char *path) {
    char expanded[PATH_MAX];
    return forms_path(path, expanded, sizeof expanded) ? text_copy(file, expanded, strlen(expanded)) : nullptr;
}

static char *file_load(const char *path, size_t *length) {
    FILE *stream = fopen(path, "rb");
    if (!stream)
        return nullptr;
    char *bytes = nullptr;
    long  size;
    if (fseek(stream, 0, SEEK_END) == 0 && (size = ftell(stream)) >= 0 && fseek(stream, 0, SEEK_SET) == 0 &&
        (bytes = malloc(size + 1)) && fread(bytes, 1, size, stream) == (size_t)size) {
        *length = size;
    } else {
        free(bytes);
        bytes = nullptr;
    }
    fclose(stream);
    return bytes;
}

// A new, empty source, last in the file's list.
static Source *source_add(forms_file *file, const char *path) {
    Source *source = take(file, sizeof *source);
    char   *copy = text_copy(file, path, strlen(path));
    if (!source || !copy)
        return nullptr;
    *source = (Source){.path = copy, .all = {.type = FORMS_LIST}};
    Source **last = &file->sources;
    while (*last)
        last = &(*last)->next;
    *last = source;
    return source;
}

static void froms_splice(forms_file *file, Source *source);

static void source_parse(forms_file *file, Source *source, const char *bytes, size_t length, int32_t line) {
    Reader reader = {.file = file, .path = source->path, .at = bytes, .end = bytes + length, .line = line};
    if (items_read(&reader, 0, &source->all))
        froms_splice(file, source);
    else
        source->all = (forms_value){.type = FORMS_LIST};
}

// The source at path, read once and listed even when it cannot be read, so a watch covers it.
static const Source *source_read(forms_file *file, const char *path) {
    for (Source *source = file->sources; source; source = source->next)
        if (strcmp(source->path, path) == 0)
            return source;
    Source *source = source_add(file, path);
    if (!source)
        return nullptr;
    size_t length;
    char  *bytes = file_load(path, &length);
    if (!bytes) {
        source->missing = errno == ENOENT;
        if (!source->missing)
            problem_set(file, path, 0, "cannot read the file");
        return source;
    }
    source_parse(file, source, bytes, length, 1);
    free(bytes);
    return source;
}

static bool form_append(forms_value **forms, uint32_t *count, uint32_t *capacity, const forms_value *form) {
    if (*count == *capacity) {
        uint32_t     grown_capacity = *capacity ? *capacity * 2 : 8;
        forms_value *grown = realloc(*forms, grown_capacity * sizeof **forms);
        if (!grown)
            return false;
        *forms = grown;
        *capacity = grown_capacity;
    }
    (*forms)[(*count)++] = *form;
    return true;
}

// The forms of the file a form (from "PATH" :kind) names; 0 when it is missing or the form is wrong.
static const forms_value *from_file_forms(forms_file *file, const char *within, const forms_value *form) {
    const forms_value *items = form->items;
    if (form->length != 3 || items[1].type != FORMS_TEXT || items[2].type != FORMS_SYMBOL || items[2].text[0] != ':') {
        problem_set(file, within, 0, "a from form takes (from \"PATH\" :kind)");
        return nullptr;
    }
    char *expanded = path_expand(file, items[1].text);
    if (!expanded) {
        problem_set(file, items[1].text, 0, "from takes a full path or ~/");
        return nullptr;
    }
    const Source *source = source_read(file, expanded);
    return source && !source->missing ? &source->all : nullptr;
}

// Each top-level (from "PATH" :kind) becomes, in its place, every form of that kind in PATH.
static void froms_splice(forms_file *file, Source *source) {
    forms_value *forms = nullptr;
    uint32_t     count = 0, capacity = 0;
    bool         spliced = false, ok = true;
    for (uint32_t index = 0; ok && index < source->all.length; index++) {
        const forms_value *form = &source->all.items[index];
        if (strcmp(forms_kind(form), "from") != 0) {
            ok = form_append(&forms, &count, &capacity, form);
            continue;
        }
        spliced = true;
        const forms_value *included = from_file_forms(file, source->path, form);
        for (uint32_t other = 0; ok && included && other < included->length; other++)
            if (strcmp(forms_kind(&included->items[other]), form->items[2].text + 1) == 0)
                ok = form_append(&forms, &count, &capacity, &included->items[other]);
    }
    forms_value *kept = ok && spliced && count ? take(file, count * sizeof *forms) : nullptr;
    if (!ok || (spliced && count && !kept))
        problem_set(file, source->path, 0, "out of memory");
    else if (spliced) {
        if (count)
            memcpy(kept, forms, count * sizeof *forms);
        source->all = (forms_value){.type = FORMS_LIST, .length = count, .items = kept};
    }
    free(forms);
}

forms_file *forms_read(const char *path) {
    forms_file *file = calloc(1, sizeof *file);
    if (file)
        source_read(file, path);
    return file;
}

forms_file *forms_read_text(const char *name, const char *text) {
    return forms_read_text_at(name, text, 1);
}

forms_file *forms_read_text_at(const char *name, const char *text, int32_t line) {
    forms_file *file = calloc(1, sizeof *file);
    Source     *source;
    if (file && (source = source_add(file, name)))
        source_parse(file, source, text, strlen(text), line);
    return file;
}

const forms_value *forms_all(const forms_file *file) {
    static const forms_value none = {.type = FORMS_LIST};
    return file->sources ? &file->sources->all : &none;
}

const char *forms_kind(const forms_value *form) {
    if (form->type == FORMS_LIST && form->length && form->items[0].type == FORMS_SYMBOL)
        return form->items[0].text;
    return "";
}

static const forms_value *field_find(const forms_value *form, const char *key) {
    if (form->type != FORMS_LIST)
        return nullptr;
    for (uint32_t index = 1; index + 1 < form->length; index++) {
        const forms_value *item = &form->items[index];
        if (item->type == FORMS_SYMBOL && item->text[0] == ':' && strcmp(item->text + 1, key) == 0)
            return &form->items[index + 1];
    }
    return nullptr;
}

// The value of :key in the first of all's forms that has one.
static const forms_value *first_field(const forms_value *all, const char *key) {
    const forms_value *value = nullptr;
    for (uint32_t index = 0; !value && index < all->length; index++)
        value = field_find(&all->items[index], key);
    return value;
}

// value, or the value its from names, through as many from as it takes.
static const forms_value *from_follow(forms_file *file, const forms_value *value) {
    for (int depth = 0; value && strcmp(forms_kind(value), "from") == 0; depth++) {
        const forms_value *items = value->items;
        if (value->length != 3 || items[1].type != FORMS_TEXT || items[2].type != FORMS_SYMBOL || items[2].text[0] != ':') {
            problem_set(file, file->sources->path, 0, "from takes (from \"PATH\" :key)");
            return nullptr;
        }
        const char *path = items[1].text, *key = items[2].text;
        if (depth == FROM_DEPTH) {
            problem_set(file, path, 0, "from goes deeper than %d files", FROM_DEPTH);
            return nullptr;
        }
        char *expanded = path_expand(file, path);
        if (!expanded) {
            problem_set(file, path, 0, "from takes a full path or ~/");
            return nullptr;
        }
        const Source *source = source_read(file, expanded);
        if (!source || source->missing)
            return nullptr;
        if (!(value = first_field(&source->all, key + 1)))
            problem_set(file, expanded, 0, "no form has %s", key);
    }
    return value;
}

static const char *value_text(const forms_value *value) {
    return value && value->type != FORMS_LIST ? value->text : "";
}

const forms_value *forms_field(forms_file *file, const forms_value *form, const char *key) {
    return from_follow(file, field_find(form, key));
}

const char *forms_field_text(forms_file *file, const forms_value *form, const char *key) {
    return value_text(forms_field(file, form, key));
}

static bool number_text(const forms_value *value) {
    return value && value->type != FORMS_LIST && value->text[0] && !isspace((unsigned char)value->text[0]);
}

bool forms_decimal(const forms_value *value, double *number) {
    if (!number_text(value))
        return false;
    char  *end;
    double result = strtod(value->text, &end);
    if (*end || !isfinite(result))
        return false;
    *number = result;
    return true;
}

// Past int64_t's range, past is set and whole is the nearer end.
static bool whole_read(const forms_value *value, int64_t *whole, bool *past) {
    if (!number_text(value))
        return false;
    char *end;
    errno = 0;
    long long result = strtoll(value->text, &end, 10);
    if (*end)
        return false;
    *whole = result;
    *past = errno == ERANGE;
    return true;
}

bool forms_integer(const forms_value *value, int64_t low, int64_t high, int64_t *number) {
    int64_t whole;
    bool    past;
    if (!whole_read(value, &whole, &past) || past || whole < low || whole > high)
        return false;
    *number = whole;
    return true;
}

bool forms_integer_clamped(const forms_value *value, int64_t low, int64_t high, int64_t *number) {
    int64_t whole;
    bool    past;
    if (!whole_read(value, &whole, &past))
        return false;
    *number = whole < low ? low : whole > high ? high : whole;
    return true;
}

const forms_value *forms_find(forms_file *file, const char *key) {
    return from_follow(file, first_field(forms_all(file), key));
}

const char *forms_find_text(forms_file *file, const char *key) {
    return value_text(forms_find(file, key));
}

const char *forms_problem(const forms_file *file) {
    return file->problem[0] ? file->problem : nullptr;
}

const char *forms_source(const forms_file *file, uint32_t index) {
    const Source *source = file->sources;
    for (; source && index; index--)
        source = source->next;
    return source ? source->path : nullptr;
}

void forms_close(forms_file *file) {
    if (!file)
        return;
    for (Block *block = file->blocks, *next; block; block = next) {
        next = block->next;
        free(block);
    }
    free(file);
}
