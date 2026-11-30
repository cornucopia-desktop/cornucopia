# cornucopia

The cornucopia desktop: oranger, kippsrv and figer. cornucopia system, the Void live ISO, is built by
`iso/build-iso.sh`.

    ./download-deps.sh          # needs zig 0.17, for the packages of figer's terminal
    ./build.sh                  # in the build container (docker/), not on the host
    sudo ./install.sh           # into /usr; DESTDIR=... to stage it

A release, `cornucopia-01-f01.p01.o01.c01.d01-linux-x86_64.tar.gz` on GitHub, is a `/usr` tree for
`sudo tar -C / -xzf`. Its tag is the two digits in each `VERSION` file: the DE's own, then figer,
pearuser, oranger, currant and the ISO. `./build.sh --public --notes "..."` makes one from the
pushed commit.

## Run

What cornucopia takes from the distro, by upstream name. `iso/build-iso.sh` lists Void's names.

- **oranger:** wayland, libinput, libxkbcommon, libdrm, pixman, Mesa (EGL, GLES, GBM), the
  Vulkan loader, lcms2, libudev, libseat (with seatd, elogind or systemd-logind),
  libdisplay-info, libliftoff, libxcb with xcb-util-wm and xcb-util-renderutil, and Xwayland.
  wlroots is built in.
- **sc2:** wayland, libxkbcommon, the Vulkan loader and a Vulkan driver.
- **The session:** dbus, PipeWire and WirePlumber (stepped over when the login already runs
  them), xdg-utils (tray clicks), procps (`pgrep`), util-linux (`setsid`).
- **cornucopia's defaults:** foot (mod+Return and terminal autostart entries), the Adwaita icon theme.
- **`actions.conf`:** wf-recorder, grim, slurp, wl-clipboard.
- **Brightness:** dbus-send, from dbus, and elogind or systemd-logind (a laptop's backlight);
  ddcutil, with the `i2c-dev` module loaded (another monitor's own, over DDC/CI). Without
  them oranger dims the colors.
- **figer's homes:** pactl, from PulseAudio's utils (`:pw`); upower, power-profiles-daemon,
  elogind's loginctl or systemd's systemctl, and swaylock (`:power`); BlueZ's bluetoothctl and
  bash (`:bt`); NetworkManager's nmcli (`:nm`); dbus-monitor, from dbus, for changes (`:power`,
  `:bt`).

kippsrv and kippbus are static builds and need nothing.

| Folder | What |
|---|---|
| `oranger/` | the WM, a dwl fork that speaks kipp |
| `session/` | `cornucopia-session`, the session root, and the services it runs |
| `currant/` | the status bar and its popups |
| `figer/` | launcher and configurer |
| `libs/libsc2ui/` | UI library on sc2, and the theme reader |
| `libs/libsc2fields/` | the fields memfd, both sides |
| `libs/libkipp/` | kipp client |
| `libs/libbase16/` | base16 scheme reader |
| `libs/libshapes/` | the box shape and looks sc2 apps and oranger share |
| `libs/libicons/` | freedesktop icons and thumbnails as RGBA |
| `tests/` | tests across pieces |
| `iso/` | cornucopia system's live ISO and a QEMU runner |
| `docker/` | the Void build container; its glibc is cornucopia's floor |
| `patches/` | our changes to foreign code, applied by `./download-deps.sh` |
| `vendor/` | sc2, forms (libforms and formjecter), kippsrv, kipp, oket's packages, microui, base16 schemes, nanosvg, stb and wlroots, filled by `./download-deps.sh` at pinned commits |

## License

GPLv3, in `LICENSE`. oranger also carries the notices of dwl, sway and tinywl it comes from.
