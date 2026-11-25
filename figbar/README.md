# figbar

fig's status bar: one sc2 panel on the top edge, read from kippsrv, or the socket its argument
names. `figbar.conf` sets it up in forms: seven slots of pieces, the built-in ones (tags, date,
tray, notification mark) and fig's actions from `~/.config/fig/actions.conf`; the look comes
from fig's `global.conf`. figbar writes the file to `~/.config/figbar/` when none is there.

    ../build.sh                                  # once, for sc2 and the libs
    odin build . -out:build/figbar -vet -strict-style
    ../vendor/sc2/build/sc2host build/figbar [SOCKET]

The plan is Workstream S in `../ws.md`.
