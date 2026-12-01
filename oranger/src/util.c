/* See LICENSE.dwm file for copyright and license details. */
#define _XOPEN_SOURCE 700 /* realpath */
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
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

/* Written to a new file beside it, synced and renamed over it, so no crash leaves half a file;
 * through a symlink to where it points, so the link stays, and with the old file's mode. */
int
replacefile(const char *path, const char *text)
{
	char target[PATH_MAX], folder[PATH_MAX], name[PATH_MAX], temporary[2 * PATH_MAX + 16];
	struct stat status;
	mode_t mode = 0644;
	size_t length = strlen(text), written = 0;
	ssize_t count;
	int descriptor, filled;

	if (!realpath(path, target))
		snprintf(target, sizeof(target), "%s", path); /* a new file */
	else if (!stat(target, &status))
		mode = status.st_mode & 07777;
	snprintf(folder, sizeof(folder), "%s", target);
	snprintf(name, sizeof(name), "%s", target);
	snprintf(temporary, sizeof(temporary), "%s/.%s.XXXXXX", dirname(folder), basename(name));
	if ((descriptor = mkstemp(temporary)) < 0)
		return 0;
	fcntl(descriptor, F_SETFD, FD_CLOEXEC);
	while (written < length) {
		count = write(descriptor, text + written, length - written);
		if (count > 0)
			written += (size_t)count;
		else if (count == 0 || errno != EINTR)
			break;
	}
	filled = written == length && !fchmod(descriptor, mode) && !fsync(descriptor);
	filled &= !close(descriptor);
	if (!filled || rename(temporary, target)) {
		unlink(temporary);
		return 0;
	}
	return 1;
}
