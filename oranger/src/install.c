/* See LICENSE file for copyright and license details. */
#include <stdio.h>
#include <stdlib.h>
#include "oranger.h"
#include "piece.h"

/* `oranger --install` and `--uninstall`, through libpiece. A display manager lists only
 * /usr/share/wayland-sessions, so this install starts from a tty; the DE tarball puts the session
 * entry there. */

EMBED(windowsource, "src/wm-oranger.lua");
EMBED(manpage, "src/oranger.1");

#define WINDOW_SOURCE "~/.local/share/kippsrv/sources.d/wm-oranger.lua"
#define MAN_PAGE "~/.local/share/man/man1/oranger.1"

int
install(void)
{
	if (!piece_install_binary("oranger") || !piece_install_file("oranger", WINDOW_SOURCE, windowsource)
			|| !piece_install_file("oranger", MAN_PAGE, manpage))
		return EXIT_FAILURE;
	printf("installed. Start it from a tty as: oranger\n");
	return EXIT_SUCCESS;
}

int
uninstall(void)
{
	static const char *const owned[] = {"~/.local/bin/oranger", WINDOW_SOURCE, MAN_PAGE, "~/.config/oranger", "~/.local/state/oranger"};
	return piece_uninstall("oranger", owned, LENGTH(owned)) ? EXIT_SUCCESS : EXIT_FAILURE;
}
