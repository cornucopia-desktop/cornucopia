/* See LICENSE.dwm file for copyright and license details. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>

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
