<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/ram-dark.png">
  <img src="assets/ram.png" width="120" alt="the cornucopia ram">
</picture>

# cornucopia

The cornucopia desktop: oranger, kippsrv and figer, with currant's bar and pearuser for files.
cornucopia system, the Void live ISO, is built by `iso/build-iso.sh`.

    ./download-deps.sh
    ./build.sh                  # every piece; ./build.sh pearuser for one, and only the libs it links
    sudo ./install.sh           # into /usr; DESTDIR=... to stage it

The build takes from PATH: zig, odin, rust and cargo-about at the versions `docker/Dockerfile` pins,
and a C compiler, pkg-config, meson, ninja, glslc (shaderc), wayland-scanner and the headers of
oranger's libraries under Run. It links against the host's glibc. A release is built by
`release.yml` in the Void container, as Void's glibc is cornucopia's floor.

A release, `cornucopia-01-f01.p01.o01.c01.d01-linux-x86_64.tar.gz` on GitHub, is a `/usr` tree for
`sudo tar -C / -xzf`. Beside it, figer, pearuser and oranger each come as one binary, which
`--install` puts in `~/.local`. pearuser is only there, not in the tree. Every binary prints
`--version`, `--license` and its README with `--readme`.

The tag is the two digits in each `VERSION` file: the DE's own, then figer, pearuser, oranger,
currant and the ISO. `./release.sh --notes "..."` makes one from the pushed commit.

## Run

What cornucopia takes from the distro, by upstream name. `iso/build-iso.sh` lists Void's names.

- **oranger:** wayland, libinput, libxkbcommon, libdrm, pixman, Mesa (EGL, GLES, GBM), the
  Vulkan loader, lcms2, libudev, libseat (with seatd, elogind or systemd-logind),
  libdisplay-info, libliftoff, libxcb with xcb-util-wm and xcb-util-renderutil, and Xwayland.
  wlroots is built in.
- **sc2:** wayland, libxkbcommon, the Vulkan loader and a Vulkan driver.
- **The session:** dbus, PipeWire and WirePlumber (stepped over when the login already runs
  them), xdg-utils (tray clicks), procps (`pgrep`), util-linux (`setsid`), curl (the weather); xdg-desktop-portal with its wlr and gtk backends
  (screen sharing, file pickers).
- **cornucopia's defaults:** foot, started through xdg-terminal-exec (mod+Return and terminal autostart
  entries); the Adwaita icon theme; swaylock with swayidle, which locks after five idle minutes; helix
  and yazi, for the text console.
- **`actions.conf`:** wf-recorder, grim, slurp, wl-clipboard.
- **Brightness:** dbus-send, from dbus, and elogind or systemd-logind (a laptop's backlight);
  ddcutil, with the `i2c-dev` module loaded (another monitor's own, over DDC/CI). Without
  them oranger dims the colors.
- **figer's homes:** pactl, from PulseAudio's utils (`:pw`); upower, power-profiles-daemon,
  elogind's loginctl or systemd's systemctl, and swaylock (`:power`); BlueZ's bluetoothctl and
  bash (`:bt`); NetworkManager's nmcli (`:nm`); dbus-monitor, from dbus, for changes (`:power`,
  `:bt`); util-linux's lsblk and udisks2's udisksctl (`:drives`); xdg-utils' xdg-mime
  (`:defaults`); sudo with xbps (`:pkg`) and dinit's dinitctl (`:svc`).
- **pearuser:** bash, for its command line; lsblk and udisksctl, for drives.

kippsrv and kippbus are static builds and need nothing.

| Folder | What |
|---|---|
| `oranger/` | the WM, a dwl fork that speaks kipp |
| `session/` | `cornucopia-session`, the session root, and the services it runs |
| `currant/` | the status bar |
| `figer/` | launcher and configurer |
| `pearuser/` | files, text and images in tabs |
| `libs/libsc2ui/` | UI library on sc2, and the theme reader |
| `libs/libsc2fields/` | the fields memfd, both sides |
| `libs/libkipp/` | kipp client |
| `libs/libpiece/` | a standalone piece's `--version`, `--license`, `--readme`, `--install` and `--uninstall` |
| `libs/libbase16/` | base16 scheme reader |
| `libs/libshapes/` | the box shape and looks sc2 apps and oranger share |
| `libs/libraster/` | pixels from files as RGBA: icons, images, thumbnails |
| `libs/libterminal/` | a shell on a pty, read by libghostty-vt, for figer and pearuser |
| `libs/libdrives/` | disks as lsblk gives them, for figer and pearuser |
| `libs/libpearline/` | pearline, a command line that is bash plus Lua ops |
| `tests/` | tests across pieces |
| `tools/` | `bake`, a standalone's config with cornucopia's froms resolved, and `notices.sh` for `--license` |
| `iso/` | cornucopia system's live ISO and a QEMU runner |
| `docker/` | the Void build container; its glibc is cornucopia's floor |
| `assets/` | the ram |
| `website/` | the project page, static; `build-fonts.sh` makes its fonts from `vendor/fonts` |
| `patches/` | our changes to foreign code, applied by `./download-deps.sh` |
| `vendor/` | sc2, forms (libforms and formjecter), kippsrv, kipp, microui, base16 schemes, nanosvg, stb, wlroots, void-mklive, dinit-void and the IosevkaTerm Nerd Font, filled by `./download-deps.sh` at pinned commits |

## License

GPLv3, in `LICENSE`. oranger also carries the notices of dwl, sway and tinywl it comes from.
