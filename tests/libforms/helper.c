// Reads argv[2] as the text of a file named argv[1]; prints its problem, or "none".
#include <stdio.h>
#include "forms.h"

int main(int count, char **arguments) {
    if (count != 3)
        return 2;
    forms_file *file = forms_read_text(arguments[1], arguments[2]);
    if (!file)
        return 1;
    const char *problem = forms_problem(file);
    puts(problem ? problem : "none");
    forms_close(file);
    return 0;
}
