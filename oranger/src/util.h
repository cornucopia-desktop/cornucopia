/* See LICENSE.dwm file for copyright and license details. */

#include <sys/types.h>

/* a file built in, then a 0 byte; NAME##end is where the file ends */
#define EMBED(NAME, PATH) \
	__asm__(".section .rodata\n.global " #NAME "\n" #NAME ":\n.incbin \"" PATH "\"\n" \
			".global " #NAME "end\n" #NAME "end:\n.byte 0\n.previous\n"); \
	extern const char NAME[], NAME##end[]

void die(const char *format, ...);
void *ecalloc(size_t count, size_t size);
void *erealloc(void *pointer, size_t size);
int fd_set_nonblock(int descriptor);
char *readbytes(const char *path, size_t *length);
char *readwhole(const char *path);
void makeparents(char *path);
int replacefile(const char *path, const char *text);
int writeover(const char *target, const char *bytes, size_t length, mode_t mode);
