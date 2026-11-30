# currant

cornucopia's status bar and its popups, all sc2 programs, read from kippsrv, or the socket their
argument names. One file, `currant.conf`, sets them up in forms; its `(bar ...)` form lays out the
bar in seven slots of pieces, the built-in ones (tags, date, tray, notification mark, weather) and
cornucopia's actions from `~/.config/cornucopia/actions.conf`; the look comes from cornucopia's `global.conf`. The bar
writes the file to `~/.config/currant/` when none is there.

`src/bar/` is the bar, `currant`: one sc2 panel on the top edge, in Odin. A click on the date,
the mark, the weather or a tray icon's menu opens a popup from `src/popups/`: a small C program on
sc2, `cur-calendar`, `cur-notifications`, `cur-weather` or `cur-tray-menu`, in
the bar's look. Escape, or a click anywhere else, closes it.

    ../build.sh                                  # once, for sc2 and the libs
    ./build.sh                                   # build/currant and build/cur-*
    PATH=$PWD/build:$PATH ../vendor/sc2/build/sc2 build/currant [SOCKET]
