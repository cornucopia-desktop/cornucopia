/* See LICENSE file for copyright and license details. */
#define _XOPEN_SOURCE 700 /* nftw */
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "oranger.h"
#include "forms.h"

/* `oranger --install` and `--uninstall`, shaped like kippsrv's: each path printed as it is written
 * or removed. A display manager lists only /usr/share/wayland-sessions, so this install starts
 * from a tty; the DE tarball puts the session entry there. */

EMBED(windowsource, "src/wm-oranger.lua");
EMBED(manpage, "src/oranger.1");

#define BINARY "~/.local/bin/oranger"
#define WINDOW_SOURCE "~/.local/share/kippsrv/sources.d/wm-oranger.lua"
#define MAN_PAGE "~/.local/share/man/man1/oranger.1"

static int
expand(const char *path, char *expanded)
{
	if (forms_path(path, expanded, PATH_MAX))
		return 1;
	fprintf(stderr, "oranger: %s does not expand; is $HOME set?\n", path);
	return 0;
}

static int
writetext(const char *path, const char *text)
{
	char target[PATH_MAX];
	if (!expand(path, target))
		return 0;
	makeparents(target);
	if (!replacefile(target, text)) {
		fprintf(stderr, "oranger: cannot write %s\n", target);
		return 0;
	}
	printf("  %s\n", target);
	return 1;
}

static int
writebinary(void)
{
	char target[PATH_MAX], running[PATH_MAX];
	char *bytes;
	size_t length;
	int written;

	if (!expand(BINARY, target))
		return 0;
	makeparents(target);
	if (realpath("/proc/self/exe", running) && !strcmp(running, target)) {
		printf("  %s\n", target);
		return 1;
	}
	if (!(bytes = readbytes("/proc/self/exe", &length))) {
		fprintf(stderr, "oranger: cannot read its own binary\n");
		return 0;
	}
	written = writeover(target, bytes, length, 0755);
	free(bytes);
	if (!written) {
		fprintf(stderr, "oranger: cannot write %s\n", target);
		return 0;
	}
	printf("  %s\n", target);
	return 1;
}

static int
onpath(const char *folder)
{
	const char *entry = getenv("PATH");
	size_t length = strlen(folder);
	while (entry && *entry) {
		if (!strncmp(entry, folder, length) && (entry[length] == ':' || !entry[length]))
			return 1;
		entry = strchr(entry, ':');
		entry = entry ? entry + 1 : NULL;
	}
	return 0;
}

int
install(void)
{
	char binaries[PATH_MAX];

	if (!writebinary() || !writetext(WINDOW_SOURCE, windowsource) || !writetext(MAN_PAGE, manpage))
		return EXIT_FAILURE;
	if (expand("~/.local/bin", binaries) && !onpath(binaries))
		printf("  %s is not on your PATH. Add it:\n    export PATH=\"%s:$PATH\"\n", binaries, binaries);
	printf("installed. Start it from a tty as: oranger\n");
	return EXIT_SUCCESS;
}

static int
removeentry(const char *path, const struct stat *status, int kind, struct FTW *walk)
{
	return remove(path);
}

int
uninstall(void)
{
	static const char *const owned[] = {BINARY, WINDOW_SOURCE, MAN_PAGE, "~/.config/oranger", "~/.local/state/oranger"};
	char path[PATH_MAX];
	struct stat status;
	size_t index;
	int removed = 0, failed = 0;

	for (index = 0; index < sizeof(owned) / sizeof(owned[0]); index++) {
		if (!expand(owned[index], path))
			return EXIT_FAILURE;
		if (lstat(path, &status))
			continue;
		if (S_ISDIR(status.st_mode) ? nftw(path, removeentry, 16, FTW_DEPTH | FTW_PHYS) : unlink(path)) {
			fprintf(stderr, "  cannot remove %s\n", path);
			failed++;
			continue;
		}
		printf("  removed %s\n", path);
		removed++;
	}
	if (failed) {
		fprintf(stderr, "uninstall left files it had no rights to remove.\n");
		return EXIT_FAILURE;
	}
	printf(removed ? "uninstalled.\n" : "nothing of oranger is here to remove.\n");
	return EXIT_SUCCESS;
}
