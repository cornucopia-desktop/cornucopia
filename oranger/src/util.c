/* See LICENSE.dwm file for copyright and license details. */
#define _XOPEN_SOURCE 700 /* realpath */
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

/* the whole file, \0 ended, or NULL */
char *
readwhole(const char *path)
{
	FILE *stream = fopen(path, "r");
	char *text = NULL;
	long size;

	if (!stream)
		return NULL;
	if (fseek(stream, 0, SEEK_END) == 0 && (size = ftell(stream)) >= 0 && fseek(stream, 0, SEEK_SET) == 0) {
		text = ecalloc((size_t)size + 1, 1);
		if (fread(text, 1, (size_t)size, stream) != (size_t)size) {
			free(text);
			text = NULL;
		}
	}
	fclose(stream);
	return text;
}

/* each folder above path, made when missing */
void
makeparents(char *path)
{
	char *slash;
	for (slash = strchr(path + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
		*slash = '\0';
		mkdir(path, 0755);
		*slash = '/';
	}
}

/* Written beside the file and renamed over it, so no crash leaves half a file; through a
 * symlink to where it points, so the link stays, and with the old file's mode. */
int
replacefile(const char *path, const char *text)
{
	char target[PATH_MAX], temporary[PATH_MAX + 8];
	struct stat status;
	mode_t mode = 0644;
	FILE *stream;
	int written;

	if (!realpath(path, target))
		snprintf(target, sizeof(target), "%s", path); /* a new file */
	else if (!stat(target, &status))
		mode = status.st_mode & 07777;
	snprintf(temporary, sizeof(temporary), "%s.new", target);
	if (!(stream = fopen(temporary, "w")))
		return 0;
	written = fputs(text, stream) != EOF;
	written &= fclose(stream) != EOF;
	if (!written || chmod(temporary, mode) || rename(temporary, target)) {
		unlink(temporary);
		return 0;
	}
	return 1;
}
