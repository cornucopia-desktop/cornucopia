# figer

Launcher and configurer: a query row, an area that a home or the terminal fills, and a CL. One
sc2 program on libsc2ui, one binary. Its one config, `figer.conf`, is the look, taken from fig's
`global.conf`; figer writes it to `~/.config/figer/` when none is there.

    ../build.sh                                  # once, for sc2 and the libs
    odin build . -out:build/figer -vet -strict-style
    ../vendor/sc2/build/sc2host build/figer

A home is one file here. Type `:nm` and the area is the nm home's. To add one, drop in a file that
appends itself to `homes` from an `@(init)` proc, as `apps.odin` does, and build again.

The plan is `ws.md`.
