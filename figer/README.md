# figer

Launcher and configurer: a query row, an area that a home or the terminal fills, and a CL. One
sc2 program on libsc2ui, one binary, no config files.

    ../vendor/sc2/build.sh && ../libsc2ui/build.sh
    ../libforms/build.sh && ../libbase16/build.sh && ../libicons/build.sh && ../libshapes/build.sh
    odin build . -out:build/figer -vet -strict-style
    ../vendor/sc2/build/sc2host build/figer

A home is one file here. Type `:nm` and the area is the nm home's. To add one, drop in a file that
appends itself to `homes` from an `@(init)` proc, as `apps.odin` does, and build again.

The plan is `ws.md`.
