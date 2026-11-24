/* See LICENSE.dwm file for copyright and license details. */

void die(const char *format, ...);
void *ecalloc(size_t count, size_t size);
void *erealloc(void *pointer, size_t size);
int fd_set_nonblock(int descriptor);
char *readwhole(const char *path);
void makeparents(char *path);
int replacefile(const char *path, const char *text);
