# figbar

fig's status bar: one sc2 panel on the top edge, read from kippsrv, or the socket its argument
names. `figbar.conf` sets it up in forms: seven slots of pieces, the built-in ones (tags, date,
tray, notification mark, weather) and fig's actions from `~/.config/fig/actions.conf`; the look comes
from fig's `global.conf`. figbar writes the file to `~/.config/figbar/` when none is there.

A click on the date, the mark, the weather or a tray icon's menu opens a popup from
`src/popups/`: a small C program on sc2, `figbar-calendar`, `figbar-notifications`,
`figbar-weather` or `figbar-tray-menu`, in figbar.conf's look. Escape, or a click anywhere else, closes it.

    ../build.sh                                  # once, for sc2 and the libs
    ./build.sh                                   # build/figbar and build/figbar-*
    PATH=$PWD/build:$PATH ../vendor/sc2/build/sc2host build/figbar [SOCKET]

The plan is Workstream S in `../ws.md`.
