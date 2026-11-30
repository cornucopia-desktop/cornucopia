# libsc2ui

Shared UI library for cornucopia apps. microui (vendored, `patches/microui/` for our changes) lays out
widgets with one cell as its unit; the lib turns its commands into sc2 cells, feeds it sc2's
input, and draws in pixels what cells cannot. Apps embed `ui.App` and call `ui.run`.

    ./build.sh         # once, for sc2 (whose FreeType it links) and the libs
    odin build libs/libsc2ui/src/demo -out:libs/libsc2ui/build/demo -collection:libs=libs
    vendor/sc2/build/sc2 libs/libsc2ui/build/demo

Each app reads `~/.config/<config_path>` (`currant/currant.conf`; figer, with no config of its
own, `cornucopia/global.conf`), writing its built-in one (`App.config_built_in`) there when none
is there, and reloads it when it or a file it takes from changes. `:icons` names the icon theme;
a key the file lacks takes the built-in `global.conf`'s. The colors, the font and the cell size
are sc2's, from `~/.config/sc2/sc2.conf`. List rows are items: an icon from libicons and a label.

`information_flags` gives an app `--version`, `--license` and `--readme`, and `install.odin` the
parts of an `--install` and `--uninstall` into `~/.local`.
