// libforms: fig's .conf reader (decisions 11, 12 in ../ws.md). Lists, symbols, "text" and `;`
// comments; nothing is evaluated. A form is a kind, then `:key value` pairs:
//     (button :icon "󰔎" :run "bar-actions nightlight")
// A value may be (from "PATH" :key): the value of :key in the first form of PATH that has one.
// A form (from "PATH" :kind) is every form of that kind in PATH, in its place:
//     (from "~/.config/fig/actions.conf" :action)
// PATH is full or starts with ~/; ~/.config/ is $XDG_CONFIG_HOME and ~/.local/share/ is
// $XDG_DATA_HOME, when set. A file that is not there holds no forms and is no problem, so a from
// naming one is a missing value, or no forms.
#ifndef FORMS_H
#define FORMS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { FORMS_SYMBOL, FORMS_TEXT, FORMS_LIST };

typedef struct forms_value forms_value;
struct forms_value {
    int32_t      type;
    uint32_t     length;  // bytes of a symbol or text, items of a list
    const char  *text;    // a symbol's or text's, \0 ended
    forms_value *items;   // a list's
    int32_t      line;    // where it starts in its file; 0 for one made, not read
};

typedef struct forms_file forms_file;

// Always returns a file, 0 only when out of memory; what it could not read is in forms_problem.
forms_file        *forms_read(const char *path);
forms_file        *forms_read_text(const char *name, const char *text);  // text in place of a file; name stands for its path
forms_file        *forms_read_text_at(const char *name, const char *text, int32_t line);  // text that starts at line of name
const forms_value *forms_all(const forms_file *file);  // a list of every form
const char        *forms_kind(const forms_value *form);  // its first symbol; "" when none
// Field reads follow from, so they take the file, which keeps what from read.
const forms_value *forms_field(forms_file *file, const forms_value *form, const char *key);       // 0 when missing
const char        *forms_field_text(forms_file *file, const forms_value *form, const char *key);  // a symbol or text; "" otherwise
// :key's value in the first form that has one.
const forms_value *forms_find(forms_file *file, const char *key);       // 0 when missing
const char        *forms_find_text(forms_file *file, const char *key);  // a symbol or text; "" otherwise
const char        *forms_problem(const forms_file *file);  // "PATH:LINE: what"; the first one, 0 when none
const char        *forms_source(const forms_file *file, uint32_t index);  // the files read so far, path first; 0 past the end
// A symbol's or text's number; false, and number left as it was, when value is not all one number.
bool               forms_decimal(const forms_value *value, double *number);  // a finite one
bool               forms_integer(const forms_value *value, int64_t low, int64_t high, int64_t *number);  // a whole one, false outside low to high
bool               forms_integer_clamped(const forms_value *value, int64_t low, int64_t high, int64_t *number);  // a whole one, the nearer end outside low to high
// PATH as from takes it, full; false when it is neither full nor ~/, or does not fit in size.
bool               forms_path(const char *path, char *expanded, size_t size);
void               forms_close(forms_file *file);

#ifdef __cplusplus
}
#endif

#endif
