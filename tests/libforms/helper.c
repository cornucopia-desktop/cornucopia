// problem NAME TEXT: reads TEXT as a file named NAME; prints its problem, or "none".
// number LOW HIGH VALUE: reads (n :v VALUE); prints forms_decimal, forms_integer and
// forms_integer_clamped of :v, each a number or "refused", one a line.
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "forms.h"

static int problem(const char *name, const char *text) {
    forms_file *file = forms_read_text(name, text);
    if (!file)
        return 1;
    const char *problem = forms_problem(file);
    puts(problem ? problem : "none");
    forms_close(file);
    return 0;
}

static int number(int64_t low, int64_t high, const char *value_text) {
    char text[4096];
    snprintf(text, sizeof text, "(n :v %s)", value_text);
    forms_file *file = forms_read_text("/number.conf", text);
    if (!file)
        return 1;
    const forms_value *value = forms_field(file, &forms_all(file)->items[0], "v");
    double  decimal;
    int64_t integer, clamped;
    forms_decimal(value, &decimal) ? printf("%.17g\n", decimal) : puts("refused");
    forms_integer(value, low, high, &integer) ? printf("%" PRId64 "\n", integer) : puts("refused");
    forms_integer_clamped(value, low, high, &clamped) ? printf("%" PRId64 "\n", clamped) : puts("refused");
    forms_close(file);
    return 0;
}

int main(int count, char **arguments) {
    if (count == 4 && !strcmp(arguments[1], "problem"))
        return problem(arguments[2], arguments[3]);
    if (count == 5 && !strcmp(arguments[1], "number"))
        return number(strtoll(arguments[2], nullptr, 10), strtoll(arguments[3], nullptr, 10), arguments[4]);
    return 2;
}
