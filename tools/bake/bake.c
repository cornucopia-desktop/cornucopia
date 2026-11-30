// bake: a piece's config with cornucopia's froms resolved, for its standalone binary to carry.
//     bake ROOT SOURCE OUTPUT
// A from naming ~/.config/cornucopia/NAME or /usr/share/cornucopia/NAME takes ROOT/NAME, the copy the
// DE tarball ships. One inside a form becomes the value; one standing alone becomes the forms of
// that kind, once per file. Other froms, comments and layout stay as they are. A value ROOT/NAME
// lacks is an error, so a build never carries a from it cannot resolve.
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "forms.h"

static const char *const homes[] = {"~/.config/cornucopia/", "/usr/share/cornucopia/"};

typedef struct {
    const char *root;
    char        spliced[16][PATH_MAX];  // files whose forms were written already
    int         spliced_count;
} Bake;

static char *file_load(const char *path) {
    FILE *stream = fopen(path, "rb");
    char *text = nullptr;
    long  size;
    if (!stream)
        return nullptr;
    if (fseek(stream, 0, SEEK_END) == 0 && (size = ftell(stream)) >= 0 && fseek(stream, 0, SEEK_SET) == 0 &&
        (text = malloc(size + 1)) && fread(text, 1, size, stream) == (size_t)size) {
        text[size] = '\0';
    } else {
        free(text);
        text = nullptr;
    }
    fclose(stream);
    return text;
}

static void value_write(FILE *output, const forms_value *value) {
    switch (value->type) {
    case FORMS_SYMBOL:
        fputs(value->text, output);
        break;
    case FORMS_TEXT:
        fputc('"', output);
        for (const char *at = value->text; *at; at++) {
            if (*at == '"' || *at == '\\')
                fputc('\\', output);
            fputc(*at, output);
        }
        fputc('"', output);
        break;
    case FORMS_LIST:
        fputc('(', output);
        for (uint32_t index = 0; index < value->length; index++) {
            if (index)
                fputc(' ', output);
            value_write(output, &value->items[index]);
        }
        fputc(')', output);
        break;
    }
}

// ROOT/NAME for a path in one of homes; false for any other path.
static bool local_path(const Bake *bake, const char *path, char local[PATH_MAX]) {
    for (size_t index = 0; index < sizeof homes / sizeof homes[0]; index++) {
        size_t length = strlen(homes[index]);
        if (strncmp(path, homes[index], length) == 0) {
            snprintf(local, PATH_MAX, "%s/%s", bake->root, path + length);
            return true;
        }
    }
    return false;
}

// The from in text, written resolved; false when it cannot be.
static bool from_write(Bake *bake, FILE *output, const char *text, bool alone) {
    // Inside a form, as libforms splices a from that stands alone when it reads it.
    char *wrapped = nullptr;
    if (asprintf(&wrapped, "(bake %s)", text) < 0)
        return false;
    forms_file        *from = forms_read_text("a from", wrapped);
    const forms_value *all = forms_all(from);
    const forms_value *form = all->length == 1 && all->items[0].length == 2 ? &all->items[0].items[1] : nullptr;
    free(wrapped);
    char               local[PATH_MAX];
    bool               written = false;
    if (!form || form->type != FORMS_LIST || form->length != 3 || form->items[1].type != FORMS_TEXT ||
        form->items[2].type != FORMS_SYMBOL || form->items[2].text[0] != ':') {
        fprintf(stderr, "bake: %s is not (from \"PATH\" :key)\n", text);
    } else if (!local_path(bake, form->items[1].text, local)) {
        fputs(text, output);
        written = true;
    } else {
        const char *key = form->items[2].text + 1;
        forms_file *file = forms_read(local);
        if (access(local, R_OK) != 0) {
            fprintf(stderr, "bake: cannot read %s\n", local);
        } else if (forms_problem(file)) {
            fprintf(stderr, "bake: %s\n", forms_problem(file));
        } else if (alone) {
            bool seen = false;
            for (int index = 0; index < bake->spliced_count; index++)
                seen |= strcmp(bake->spliced[index], local) == 0;
            const forms_value *forms = forms_all(file);
            for (uint32_t index = 0; !seen && index < forms->length; index++) {
                if (strcmp(forms_kind(&forms->items[index]), key) == 0) {
                    value_write(output, &forms->items[index]);
                    fputc('\n', output);
                }
            }
            if (seen) {
                written = true;
            } else if (bake->spliced_count == (int)(sizeof bake->spliced / sizeof bake->spliced[0])) {
                fprintf(stderr, "bake: more files spliced than it keeps\n");
            } else {
                snprintf(bake->spliced[bake->spliced_count++], PATH_MAX, "%s", local);
                written = true;
            }
        } else if (forms_find(file, key)) {
            value_write(output, forms_find(file, key));
            written = true;
        } else {
            fprintf(stderr, "bake: %s has no :%s\n", local, key);
        }
        forms_close(file);
    }
    forms_close(from);
    return written;
}

// Where the form opened at text ends, past its ); 0 when it never closes.
static const char *form_end(const char *text) {
    int depth = 0;
    for (const char *at = text; *at; at++) {
        if (*at == ';') {
            at += strcspn(at, "\n");
            if (!*at)
                return nullptr;
        } else if (*at == '"') {
            for (at++; *at && *at != '"'; at++)
                at += at[0] == '\\' && at[1];
            if (!*at)
                return nullptr;
        } else if (*at == '(') {
            depth++;
        } else if (*at == ')' && --depth == 0) {
            return at + 1;
        }
    }
    return nullptr;
}

static bool bake_write(Bake *bake, FILE *output, const char *text) {
    int depth = 0;
    for (const char *at = text; *at;) {
        if (*at == ';') {
            size_t length = strcspn(at, "\n");
            fwrite(at, 1, length, output);
            at += length;
        } else if (*at == '"') {
            const char *start = at;
            for (at++; *at && *at != '"'; at++)
                at += at[0] == '\\' && at[1];
            at += *at == '"';
            fwrite(start, 1, at - start, output);
        } else if (*at == '(' && strncmp(at + 1, "from", 4) == 0 && strchr(" \t\r\n", at[5])) {
            const char *end = form_end(at);
            if (!end) {
                fprintf(stderr, "bake: a from that never closes\n");
                return false;
            }
            char *from = strndup(at, end - at);
            bool  written = from && from_write(bake, output, from, depth == 0);
            free(from);
            if (!written)
                return false;
            at = end;
        } else {
            depth += (*at == '(') - (*at == ')');
            fputc(*at++, output);
        }
    }
    return true;
}

int main(int argument_count, char **arguments) {
    if (argument_count != 4) {
        fprintf(stderr, "usage: bake ROOT SOURCE OUTPUT\n");
        return 2;
    }
    Bake  bake = {.root = arguments[1]};
    char *text = file_load(arguments[2]);
    if (!text) {
        fprintf(stderr, "bake: cannot read %s\n", arguments[2]);
        return 1;
    }
    char staged[PATH_MAX];
    snprintf(staged, sizeof staged, "%s.partial", arguments[3]);
    FILE *output = fopen(staged, "wb");
    bool  baked = output && bake_write(&bake, output, text);
    baked = output && fclose(output) == 0 && baked;
    free(text);
    if (!baked || rename(staged, arguments[3]) != 0) {
        fprintf(stderr, "bake: cannot write %s\n", arguments[3]);
        remove(staged);
        return 1;
    }
    return 0;
}
