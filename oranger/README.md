# oranger

The window manager of the fig desktop environment. A fork of [dwl] (9b11a49), carrying the
parts of hedl (github.com/ItsNotPaths/hedl-wm) worth keeping: the Lua config and layouts with
their watchdog, bind spec parsing, config layering, window and monitor rules, gaps, opacity,
animation, screen capture and input defaults.

## Build

wlroots 0.20, wayland, xkbcommon, libinput, pixman, Lua 5.4, and xcb for XWayland.

    make            # builds build/oranger
    make install

`make XWAYLAND= XLIBS=` builds without XWayland.

## Config

`$XDG_CONFIG_HOME/oranger/oranger.lua`, falling back to the shipped `oranger.lua` in
`$(DATADIR)/oranger`. `ORANGER_CONFIG` names a file directly.

[dwl]: https://codeberg.org/dwl/dwl
