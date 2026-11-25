# fig

The fig desktop: oranger, kippsrv and figer. fig system (the Void overlay and ISO) is built from
the old fig repo.

    ./download-deps.sh

| Folder | What |
|---|---|
| `oranger/` | the WM, a dwl fork that speaks kipp |
| `session/` | `fig-session`, the session root, and the services it runs |
| `figer/` | launcher and configurer |
| `libsc2ui/` | UI library on sc2, and the theme reader |
| `libsc2fields/` | the fields memfd, both sides |
| `libkipp/` | kipp client |
| `libforms/` | `.conf` forms reader |
| `formjecter/` | puts global.conf's values into other programs' config lines |
| `libbase16/` | base16 scheme reader |
| `libshapes/` | the box shape and looks sc2 apps and oranger share |
| `libicons/` | freedesktop icons and thumbnails as RGBA |
| `tests/` | tests across pieces |
| `vendor/` | sc2, kippsrv, kipp, oket's packages, microui, base16 schemes, nanosvg and stb, filled by `./download-deps.sh` at pinned commits |
