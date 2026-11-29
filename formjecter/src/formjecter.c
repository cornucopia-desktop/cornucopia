// formjecter: puts values from forms into lines of other programs' config files. Reads
// ~/.config/formjecter/formjecter.conf, written from the built-in one when missing, applies every
// inject form once and exits; 1 when any form was not applied.
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "forms.h"

#define EMBED(NAME, PATH)                                                                         \
    __asm__(".section .rodata\n.global " #NAME "\n" #NAME ":\n.incbin \"" PATH "\"\n.byte 0\n" \
            ".previous\n");                                                                       \
    extern const char NAME[]

EMBED(built_in_config, "src/formjecter.conf");

// The whole file, \0 ended; 0 when it cannot be read.
static char *file_load(const char *path) {
    FILE *stream = fopen(path, "rb");
    if (!stream)
        return nullptr;
    char *text = nullptr;
    long  size;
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

static void folders_make(const char *path) {
    char folder[PATH_MAX];
    snprintf(folder, sizeof folder, "%s", path);
    for (char *slash = strchr(folder + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
        *slash = '\0';
        mkdir(folder, 0755);
        *slash = '/';
    }
}

// Through a file beside it, so no reader sees half of it.
static bool file_replace(const char *path, const char *text, mode_t mode) {
    char temporary[PATH_MAX];
    if (snprintf(temporary, sizeof temporary, "%s.formjecter", path) >= (int)sizeof temporary)
        return false;
    FILE *stream = fopen(temporary, "w");
    if (!stream)
        return false;
    bool written = fputs(text, stream) != EOF;
    written = fclose(stream) == 0 && written;
    if (written && chmod(temporary, mode) == 0 && rename(temporary, path) == 0)
        return true;
    remove(temporary);
    return false;
}

// A symbol or text; 0 when missing or a list.
static const char *field_text(forms_file *config, const forms_value *form, const char *key) {
    const forms_value *value = forms_field(config, form, key);
    return value && value->type != FORMS_LIST ? value->text : nullptr;
}

// Every line of text that starts with the part of line before $ and ends with the part after it
// becomes those parts around value. Returns how many did.
static size_t lines_inject(const char *text, const char *line, const char *value, FILE *output) {
    const char *mark = strchr(line, '$');
    size_t      before = mark - line, after = strlen(mark + 1), matched = 0;
    for (const char *start = text; *start;) {
        const char *end = strchrnul(start, '\n');
        size_t      length = end - start;
        if (length >= before + after && strncmp(start, line, before) == 0 &&
            strncmp(end - after, mark + 1, after) == 0) {
            fprintf(output, "%.*s%s%s", (int)before, line, value, mark + 1);
            matched++;
        } else {
            fwrite(start, 1, length, output);
        }
        start = end;
        if (*start == '\n')
            fputc(*start++, output);
    }
    return matched;
}

static bool inject(forms_file *config, const forms_value *form) {
    const char *file = field_text(config, form, "file"), *line = field_text(config, form, "line");
    const char *value = field_text(config, form, "value"), *times = field_text(config, form, "times");
    if (!file || !line) {
        printf("formjecter: an inject form needs :file and :line\n");
        return false;
    }
    const char *mark = strchr(line, '$');
    if (!mark || strchr(mark + 1, '$')) {
        printf("formjecter: %s: :line needs one $\n", file);
        return false;
    }
    if (!value) {
        printf("formjecter: %s: no :value, so the file is left as it is\n", file);
        return false;
    }
    char number[64];
    if (times) {
        double value_number, times_number;
        if (!forms_decimal(forms_field(config, form, "value"), &value_number) ||
            !forms_decimal(forms_field(config, form, "times"), &times_number) || !isfinite(value_number * times_number)) {
            printf("formjecter: %s: :times needs a number, and a :value that is one, with a finite product\n", file);
            return false;
        }
        snprintf(number, sizeof number, "%g", value_number * times_number);
        value = number;
    }

    char        path[PATH_MAX], real[PATH_MAX];
    struct stat status;
    char       *text = nullptr;
    if (!forms_path(file, path, sizeof path)) {
        printf("formjecter: %s: :file needs a full path or ~/\n", file);
        return false;
    }
    if (access(path, F_OK) != 0) {
        printf("formjecter: %s: no such file, so nothing to inject into\n", file);
        return false;
    }
    if (!realpath(path, real) || stat(real, &status) != 0 || !(text = file_load(real))) {
        printf("formjecter: %s: cannot read it\n", file);
        return false;
    }
    char  *injected = nullptr;
    size_t injected_size = 0;
    FILE  *output = open_memstream(&injected, &injected_size);
    size_t matched = output ? lines_inject(text, line, value, output) : 0;
    if (output)
        fclose(output);

    bool applied = true;
    if (!matched) {
        printf("formjecter: %s: no line like %s, so it is left as it is\n", file, line);
        applied = false;
    } else if (strcmp(injected, text) != 0 && !file_replace(real, injected, status.st_mode & 07777)) {
        printf("formjecter: %s: cannot write it\n", file);
        applied = false;
    }
    free(text);
    free(injected);
    return applied;
}

int main(void) {
    char path[PATH_MAX];
    if (!forms_path("~/.config/formjecter/formjecter.conf", path, sizeof path)) {
        printf("formjecter: no HOME, so no config\n");
        return 1;
    }
    if (access(path, F_OK) != 0) {
        folders_make(path);
        FILE *stream = fopen(path, "w");
        if (!stream || fputs(built_in_config, stream) == EOF)
            printf("formjecter: cannot write %s\n", path);
        if (stream)
            fclose(stream);
    }

    forms_file *config = forms_read(path);
    if (!config)
        return 1;
    bool applied = true;
    if (forms_problem(config)) {
        printf("formjecter: %s\n", forms_problem(config));
        applied = false;
    } else {
        const forms_value *forms = forms_all(config);
        for (uint32_t index = 0; index < forms->length; index++) {
            const forms_value *form = &forms->items[index];
            if (strcmp(forms_kind(form), "inject") == 0) {
                applied = inject(config, form) && applied;
            } else {
                printf("formjecter: no kind %s\n", forms_kind(form));
                applied = false;
            }
        }
    }
    forms_close(config);
    return applied ? 0 : 1;
}
