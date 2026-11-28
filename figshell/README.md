# figshell

fig's shell: the status bar and its popups, all sc2 programs, read from kippsrv, or the socket their
argument names. One file, `figshell.conf`, sets them up in forms; its `(bar ...)` form lays out the
bar in seven slots of pieces, the built-in ones (tags, date, tray, notification mark, weather) and
fig's actions from `~/.config/fig/actions.conf`; the look comes from fig's `global.conf`. The bar
writes the file to `~/.config/figshell/` when none is there.

`src/bar/` is the bar, `figshell-bar`: one sc2 panel on the top edge, in Odin. A click on the date,
the mark, the weather or a tray icon's menu opens a popup from `src/popups/`: a small C program on
sc2, `figshell-calendar`, `figshell-notifications`, `figshell-weather` or `figshell-tray-menu`, in
the bar's look. Escape, or a click anywhere else, closes it.

    ../build.sh                                  # once, for sc2 and the libs
    ./build.sh                                   # build/figshell-bar and build/figshell-*
    PATH=$PWD/build:$PATH ../vendor/sc2/build/sc2host build/figshell-bar [SOCKET]
