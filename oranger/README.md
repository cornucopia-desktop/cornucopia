# oranger

The window manager of the fig desktop. A hard fork of [dwl] (9b11a49) on wlroots 0.20, with
`dwl.c` split by job into `src/`.

## Build

wlroots 0.20, wayland, xkbcommon, libinput, and xcb for XWayland.

    make            # builds build/oranger
    make install

`make XWAYLAND= XLIBS=` builds without XWayland.

## Config

`src/config.def.h`, copied to `build/config.h` on the first build, as in dwl.

## State

oranger prints dwl's status lines to its `-s` child, and serves kipp on
`$XDG_RUNTIME_DIR/oranger.sock`: a reader gets a `version` line and every current fact (`focus`,
`tag/<output>/<n>`, `title/<output>`, `app/<output>`), then each change as a
`retain` or a `delete`. Requests come in on the same connection: `publish oranger/tag tag=N`,
`oranger/tab tab=N|+1|-1`, `oranger/move tab=N`, `oranger/close`, `oranger/quit`. A reader whose socket buffer fills is
dropped. `make install` puts `wm-oranger.lua` in kippsrv's `sources.d`, so kippsrv relays it all.

[dwl]: https://codeberg.org/dwl/dwl
