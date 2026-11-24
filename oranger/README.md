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

oranger prints dwl's status lines to its `-s` child.

[dwl]: https://codeberg.org/dwl/dwl
