# libsc2ui

Shared UI library for fig apps. microui (vendored, `patches/microui/` for our changes) lays out
widgets with one cell as its unit; the lib turns its commands into sc2 cells, feeds it sc2's
input, and draws in pixels what cells cannot. Apps embed `ui.App` and call `ui.run`.

    ./build.sh         # once, for sc2 (whose FreeType it links) and the libs
    odin build figlibs/libsc2ui/src/demo -out:figlibs/libsc2ui/build/demo -collection:figlibs=figlibs
    vendor/sc2/build/sc2 figlibs/libsc2ui/build/demo

Each app reads `$XDG_CONFIG_HOME/<app_id>/<app_id>.conf`, writing its built-in one
(`App.config_built_in`) there when none is there, and reloads it when it or a file it takes
from changes: `:font` the glyph font, `:icons` the icon theme. The colors, the text's font and
the cell size are sc2's, from `~/.config/sc2/sc2.conf`. List rows are items: an icon from
libicons and a label.
