// libpiece as a piece calls it. Usage: helper binary NAME | file NAME PATH TEXT | uninstall NAME PATH... |
// information NAME ARGUMENT... Exits 0 when the call gives true, 1 when false; information exits 3
// when it leaves the arguments to the piece.
#include <stdio.h>
#include <string.h>

#include "piece.h"

int main(int count, char **arguments) {
    if (count >= 3 && strcmp(arguments[1], "binary") == 0)
        return piece_install_binary(arguments[2]) ? 0 : 1;
    if (count == 5 && strcmp(arguments[1], "file") == 0)
        return piece_install_file(arguments[2], arguments[3], arguments[4]) ? 0 : 1;
    if (count >= 3 && strcmp(arguments[1], "uninstall") == 0)
        return piece_uninstall(arguments[2], (const char *const *)arguments + 3, (size_t)(count - 3)) ? 0 : 1;
    if (count >= 3 && strcmp(arguments[1], "information") == 0)
        return piece_information(arguments[2], "07", "NOTICES\n", "README\n", count - 2, arguments + 2) ? 0 : 3;
    fprintf(stderr, "usage: helper binary|file|uninstall|information ...\n");
    return 2;
}
