# libsc2ui

Shared UI library for fig apps. microui (vendored, `patches/microui/` for our changes) lays out
widgets with one cell as its unit; the lib turns its commands into sc2 cells, feeds it sc2's
input, and draws in pixels what cells cannot. Apps embed `ui.App` and call `ui.run`.

    libsc2ui/build.sh  # after vendor/sc2/build.sh, whose FreeType it links
    odin build libsc2ui/demo -out:libsc2ui/build/demo
    vendor/sc2/build/sc2host libsc2ui/build/demo

Each app reads `$XDG_CONFIG_HOME/<app_id>/theme.toml`, one helix theme file, and reloads it when
it changes; without one the colors follow sc2host's palette.
