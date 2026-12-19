/* See LICENSE.dwm file for copyright and license details. */
#define _XOPEN_SOURCE 700 /* realpath */
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "util.h"

void
die(const char *format, ...) {
	va_list arguments;

	va_start(arguments, format);
	vfprintf(stderr, format, arguments);
	va_end(arguments);

	if (format[0] && format[strlen(format)-1] == ':') {
		fputc(' ', stderr);
		perror(NULL);
	} else {
		fputc('\n', stderr);
	}

	exit(1);
}

void *
ecalloc(size_t count, size_t size)
{
	void *pointer;

	if (!(pointer = calloc(count, size)))
		die("calloc:");
	return pointer;
}

void *
erealloc(void *pointer, size_t size)
{
	if (!(pointer = realloc(pointer, size)))
		die("realloc:");
	return pointer;
}

int
fd_set_nonblock(int descriptor) {
	int flags = fcntl(descriptor, F_GETFL);
	if (flags < 0) {
		perror("fcntl(F_GETFL):");
		return -1;
	}
	if (fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) < 0) {
		perror("fcntl(F_SETFL):");
		return -1;
	}

	return 0;
}

/* returns whether all of it was written */
int
writeall(int descriptor, const char *bytes, size_t length)
{
	ssize_t count;

	while (length > 0) {
		count = write(descriptor, bytes, length);
		if (count < 0 && errno == EINTR)
			continue;
		if (count <= 0)
			return 0;
		bytes += count;
		length -= (size_t)count;
	}
	return 1;
}

/* piece_file_replace without the sync, which can hold up the main thread for a long time */
int
replacefile(const char *path, const char *text, size_t length)
{
	char target[PATH_MAX], staged[PATH_MAX + 8];
	struct stat status;
	mode_t mode = 0644;
	int descriptor, written;

	if (!realpath(path, target))
		snprintf(target, sizeof(target), "%s", path); /* a new file */
	else if (!stat(target, &status))
		mode = status.st_mode & 07777;
	snprintf(staged, sizeof(staged), "%s.XXXXXX", target);
	if ((descriptor = mkstemp(staged)) < 0)
		return 0;
	written = writeall(descriptor, text, length) && !fchmod(descriptor, mode);
	written = !close(descriptor) && written;
	if (written && !rename(staged, target))
		return 1;
	unlink(staged);
	return 0;
}
