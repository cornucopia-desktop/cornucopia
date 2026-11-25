# oranger

The window manager of the fig desktop. A hard fork of [dwl] (9b11a49) on wlroots 0.20, with
`dwl.c` split by job into `src/`.

## Build

wlroots 0.20, wayland, xkbcommon, libinput, and xcb for XWayland; from the fig tree, `../vendor`
(sc2 built, kipp, the base16 schemes) and the libs it links, each built by its own `build.sh`.

    ./build.sh      # builds build/oranger

`../install.sh` installs it with the rest of fig.

## Config

`oranger.conf`, built into the binary. On start oranger writes it to
`~/.config/oranger/oranger.conf` when none is there, then reads that file; a key it leaves out
takes the built-in value. Every option is listed and explained in the file. The bind
`(:reload)` reads it again, and so does a change to it or to a file it takes from. Problems go
to stderr.

## State

oranger prints dwl's status lines to its `-s` child, and serves kipp on
`$XDG_RUNTIME_DIR/oranger.sock`: a reader gets a `version` line and every current fact (`focus`,
`tag/<output>/<n>`, `title/<output>`, `app/<output>`), then each change as a
`retain` or a `delete`. Requests come in on the same connection: `publish oranger/tag tag=N`,
`oranger/tab tab=N|+1|-1`, `oranger/move tab=N`, `oranger/close`, `oranger/quit`. A reader whose socket buffer fills is
dropped. `../install.sh` puts `wm-oranger.lua` in kippsrv's `sources.d`, so kippsrv relays it all.

[dwl]: https://codeberg.org/dwl/dwl
