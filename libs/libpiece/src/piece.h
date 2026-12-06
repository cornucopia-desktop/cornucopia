// libpiece: a standalone piece's own command line, for oranger and the Odin pieces alike, and the
// file reads and writes C pieces share. Each install path is printed as it is written or removed,
// as kippsrv's are; one starting with ~/ is expanded as forms_path does it, XDG folders included.
#ifndef PIECE_H
#define PIECE_H

#include <stdbool.h>
#include <stddef.h>
#include <sys/types.h>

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

// The file whole: length bytes, then a 0 byte; free() it. Null when it is no regular file, cannot
// be read, or is over maximum bytes.
char *piece_file_read(const char *path, size_t maximum, size_t *length);
// As piece_file_read, for text.
char *piece_text_read(const char *path, size_t maximum);
// Each folder above path, made with mode when missing; a failure shows when the file is written.
void piece_parents_make(const char *path, mode_t mode);
// bytes into a new file beside path, synced and renamed over it with mode, so no crash leaves half
// a file. A link at path is replaced, not followed.
bool piece_file_publish(const char *path, const void *bytes, size_t length, mode_t mode);
// As piece_file_publish, through a link at path to where it points, so the link stays, and with the
// old file's mode; 0644 for a new file.
bool piece_file_replace(const char *path, const void *bytes, size_t length);

#endif
