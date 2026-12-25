# <img src="../assets/orange-logo.svg" width="64" align="center" alt="the oranger logo"> oranger

The window manager of the cornucopia desktop. A hard fork of [dwl] (9b11a49) on wlroots 0.20, with
`dwl.c` split by job into `src/`. A window with no parent is a tab and fills the area under
oranger's tab row; a window with a parent floats in its root's tab. Tags 1 to 9 are shared by all
monitors, with sway's rules. Left and right sides hold a tray of files and links, or an app.

## Build

wlroots 0.20, built static from `../vendor/wlroots`; wayland, xkbcommon, libinput, and xcb for
XWayland; from the cornucopia tree, sc2's font and FreeType objects and libforms, libbase16, libshapes,
libraster and liblock, which needs PAM's development files.

    ../build.sh     # once, for wlroots, sc2 and the libs
    ./build.sh      # builds build/oranger

## Install

`../install.sh` installs it with the rest of cornucopia. The release's own oranger binary installs
itself: `oranger --install` writes `~/.local/bin/oranger`, `wm-oranger.lua` into
`~/.local/share/kippsrv/sources.d` and the man page, and `--uninstall` takes them out. A display
manager lists only `/usr/share/wayland-sessions`, so this oranger starts from a tty. `--version`,
`--license` and `--readme` print and exit.

## Config

`oranger.conf`, built into the binary. On start oranger writes it to
`~/.config/oranger/oranger.conf` when none is there, then reads that file; a key it leaves out
takes the built-in value. Every option is listed and explained in the file. The bind
`(:reload)` reads it again, and so does a change to it or to a file it takes from. Problems go
to stderr.

## State

oranger prints dwl's status lines to its `-s` child, and serves kipp on
`$XDG_RUNTIME_DIR/oranger.sock`: a reader gets a `version` line and every current fact (`focus`,
`tag/<output>/<n>`, `title/<output>`, `app/<output>`, `client/<id>`, `dim/<output>`,
`nightlight`, `stayawake`, `lock`), then each change as a `retain` or a `delete`; a click on a tray item as
`publish tray/open uri= side=`, and a brightness key as `publish brightness/request monitor=
action=set percent=|action=step by=`, for cornucopia's brightness source in kippsrv. Requests come in
on the same connection: `publish oranger/tag tag=N`, `oranger/tab tab=N|+1|-1`,
`oranger/move tab=N`, `oranger/tray side=left|right`, `oranger/nightlight action=on|off|toggle`,
`oranger/stayawake action=on|off|toggle`, `oranger/lock`,
`oranger/dim monitor=NAME action=set percent=N|action=step by=N`, `oranger/close`,
`oranger/quit`. A reader
whose socket buffer fills is dropped. `wm-oranger.lua` is a kippsrv source file, not oranger's:
`../install.sh` puts it in kippsrv's `sources.d`, so kippsrv relays the socket as it is.

## Lock

`oranger --lock`, the bind `(:lock)` or `oranger/lock` on the socket locks the session. `--lock` returns
once no monitor shows the session, so swayidle can run it before a sleep. The screen takes the login
password, through PAM's `login` service.

An `ext-session-lock-v1` client such as swaylock works too, and takes the place of oranger's screen. If
it dies without unlocking, oranger's screen comes back. No request on the socket unlocks.

While the session is locked, `(:vt N)` is the only bind that works. If oranger crashes, the next one in
the same `$XDG_RUNTIME_DIR` starts locked, and `cornucopia-session` starts it.

## Credits

`assets/orange-slices-by-anastasiya-trefelova.png`, the default wallpaper, is a [photo] by
Anastasiya Trefelova on Pexels, turned 90° clockwise, mean shift filtered and cut to 16 colours.
Used under the [Pexels license].

[dwl]: https://codeberg.org/dwl/dwl
[photo]: https://www.pexels.com/photo/11065671/
[Pexels license]: https://www.pexels.com/license/
