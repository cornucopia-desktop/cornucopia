# libpiece

A standalone piece's own command line, one C implementation that oranger links and the Odin pieces
bind (`src/piece.odin`): `--version`, `--license` and `--readme`, and the parts of an `--install` and
`--uninstall` into `~/.local`. Each path is printed as it is written or removed, as kippsrv's are.
Files are written beside their target and renamed over it; an uninstall never follows a link.
