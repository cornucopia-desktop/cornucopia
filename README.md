# fig

The fig desktop: oranger, kippsrv and figer. fig system, the Void live ISO, is built by
`iso/build-iso.sh`.

    ./download-deps.sh          # needs zig 0.17, for the packages of figer's terminal
    ./build.sh                  # in the build container (docker/), not on the host
    sudo ./install.sh           # into /usr; DESTDIR=... to stage it

A release, `fig-X.Y.Z-linux-x86_64.tar.gz` on GitHub, is a `/usr` tree:
`sudo tar -C / -xzf fig-X.Y.Z-linux-x86_64.tar.gz`. `./build.sh --public --version X.Y.Z --notes
"..."` makes one from the pushed commit.

## Run

What fig takes from the distro, by upstream name. `iso/build-iso.sh` lists Void's names.

- **oranger:** wayland, libinput, libxkbcommon, libdrm, pixman, Mesa (EGL, GLES, GBM), the
  Vulkan loader, lcms2, libudev, libseat (with seatd, elogind or systemd-logind),
  libdisplay-info, libliftoff, libxcb with xcb-util-wm and xcb-util-renderutil, and Xwayland.
  wlroots is built in.
- **sc2host:** wayland, libxkbcommon, the Vulkan loader and a Vulkan driver.
- **The session:** dbus, PipeWire and WirePlumber (stepped over when the login already runs
  them), xdg-utils (tray clicks), procps (`pgrep`), util-linux (`setsid`).
- **fig's defaults:** foot (mod+Return and terminal autostart entries), the Adwaita icon theme.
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
| `session/` | `fig-session`, the session root, and the services it runs |
| `figshell/` | the shell: the status bar and its popups |
| `figer/` | launcher and configurer |
| `formjecter/` | puts global.conf's values into other programs' config lines |
| `figlibs/libsc2ui/` | UI library on sc2, and the theme reader |
| `figlibs/libsc2fields/` | the fields memfd, both sides |
| `figlibs/libkipp/` | kipp client |
| `figlibs/libforms/` | `.conf` forms reader |
| `figlibs/libbase16/` | base16 scheme reader |
| `figlibs/libshapes/` | the box shape and looks sc2 apps and oranger share |
| `figlibs/libicons/` | freedesktop icons and thumbnails as RGBA |
| `tests/` | tests across pieces |
| `iso/` | fig system's live ISO and a QEMU runner |
| `docker/` | the Void build container; its glibc is fig's floor |
| `patches/` | our changes to foreign code, applied by `./download-deps.sh` |
| `vendor/` | sc2, kippsrv, kipp, oket's packages, microui, base16 schemes, nanosvg, stb and wlroots, filled by `./download-deps.sh` at pinned commits |
