// libpiece: a standalone piece's own command line, for oranger and the Odin pieces alike. Each path
// is printed as it is written or removed, as kippsrv's are; one starting with ~/ is expanded
// as forms_path does it, XDG folders included.
#ifndef PIECE_H
#define PIECE_H

#include <stdbool.h>
#include <stddef.h>

// --version, --license or --readme alone in arguments: printed, and true. False for any others.
bool piece_information(const char *name, const char *version, const char *notices, const char *readme, int count,
                       char *const arguments[]);
// The running binary into ~/.local/bin/<name>, and a note when that folder is not on PATH.
bool piece_install_binary(const char *name);
// A file the install owns, as a desktop entry: text at path, written anew, its folders made.
bool piece_install_file(const char *name, const char *path, const char *text);
// Each of paths that is there, a folder whole, links removed and never followed. False when one
// could not go.
bool piece_uninstall(const char *name, const char *const paths[], size_t count);

#endif
