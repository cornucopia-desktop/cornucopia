# oranger

The window manager of the fig desktop environment. A fork of [dwl] (9b11a49), carrying the
parts of hedl (github.com/ItsNotPaths/hedl-wm) worth keeping: the Lua config and layouts with
their watchdog, bind spec parsing, config layering, window and monitor rules, gaps, opacity,
animation, screen capture and input defaults.

## Build

wlroots 0.20, wayland, xkbcommon, libinput, pixman, Lua 5.4, and xcb for XWayland. kipp's client
is compiled in from `../vendor/kipp`.

    make            # builds build/oranger
    make install

`make XWAYLAND= XLIBS=` builds without XWayland.

## Config

`$XDG_CONFIG_HOME/oranger/oranger.lua`, falling back to the shipped `oranger.lua` in
`$(DATADIR)/oranger`. `ORANGER_CONFIG` names a file directly.

## State

oranger prints dwl's status lines to its `-s` child, and retains the same state on kippsrv's
socket (`$XDG_RUNTIME_DIR/kippsrv.sock`) as `focus`, `tag/<output>/<n>`, `layout/`, `title/`,
`app/` and `status/oranger`. It dials again every two seconds while kippsrv is away, and at
start writes its claim to `$XDG_DATA_HOME/kippsrv/sources.d/wm-oranger.lua`.

[dwl]: https://codeberg.org/dwl/dwl
