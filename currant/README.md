# <img src="../assets/currant-logo.svg" width="64" align="center" alt="the currant logo"> currant

cornucopia's status bar, an sc2 program, read from kippsrv, or the socket its argument names. One
file, `currant.conf`, sets it up in forms; its `(bar ...)` form lays out the
bar in seven slots of pieces, the built-in ones (tags, date, tray, notification mark, weather, battery, night light, stay awake) and
cornucopia's actions from `~/.config/cornucopia/actions.conf`; the look comes from cornucopia's `global.conf`. The bar
writes the file to `~/.config/currant/` when none is there.

`src/bar/` is the bar, `currant`: one sc2 panel on the top edge, in Odin. A click on the date,
the mark, the weather, the battery or a tray icon's menu opens figer on its home: `:cal`, `:notif`, `:weather`,
`:power` or `:tray ITEM`. Escape, or a click on the bar, closes it.

    ../build.sh                                  # once, for sc2 and the libs
    ./build.sh                                   # build/currant
    PATH=$PWD/build:$PATH ../vendor/sc2/build/sc2 build/currant [SOCKET]
