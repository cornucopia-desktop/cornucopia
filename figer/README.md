# <img src="../assets/fig-logo.svg" width="64" align="center" alt="the figer logo"> figer

Launcher and configurer: a query row, an area that a home or the terminal fills, and a CL. One
sc2 program on libsc2ui, one binary. It has no config of its own: it takes the look from cornucopia's
`global.conf`, in `~/.config/cornucopia/` or else `/usr/share/cornucopia/`.

    ../build.sh                                  # once, for sc2, the libs and libterminal
    ./build.sh                                   # src/pages.odin from the src/pages/*.page files, then build/figer
    ../vendor/sc2/build/sc2 build/figer

The homes: `:apps`, `:pw` (audio), `:nm` (network), `:bt` (bluetooth), `:power`, `:display`,
`:drives`, `:defaults` (the app for each kind of file), `:env` (PATH, EDITOR, BROWSER), `:pkg`
(xbps), `:svc` (dinit), `:install` (only on cornucopia system's live ISO), and the bar's: `:cal`, `:notif`, `:weather` and `:tray ITEM`, which read
kippsrv. `figer :NAME [QUERY]` opens on that home; with one running, it hands that home to it over kippsrv
and closes. `:pkg` and `:svc` run as root through sudo, which asks its password
in the area once.

A home is one file in `src/`. Type `:nm` and the area is the nm home's. To add one, drop in a file that
appends itself to `homes` from an `@(init)` proc, as `src/apps.odin` does, and build again. A home is
paged or drawn. A paged home's page is `src/pages/NAME.page`, forms bound by `:name` to the fields of its
record; a wrong name or type stops the build. A drawn home, for the rare one the forms do not fit,
draws the area itself.

Escape closes figer, tab swaps the area for the terminal, and enter or escape leaves a text field.
In the app list, In a home of long lists (apps, svc), Ctrl+1 to 9 jumps: the first picks a key down the gutter, 1 to 9 then sit on the rows around it,
and the second picks one of those rows, as a click would. Escape between the two goes back.

`figer --install` puts the binary in `~/.local/bin` and its kippsrv claim, `figer.lua`, in
`~/.local/share/kippsrv/sources.d`; `--uninstall` takes both out.
