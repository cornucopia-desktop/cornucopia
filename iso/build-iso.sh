#!/bin/sh
# Builds a Void live ISO with void-mklive in the fig-void-glibc container, into iso/out/.
# oranger, sc2host, figbar and formjecter are built in the container; tty1 starts fig-session. fig's packages do not exist yet.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ -f "$root/vendor/void-mklive/mklive.sh" ] || {
	echo "build-iso.sh: no vendor/void-mklive. Run ./download-deps.sh." >&2; exit 1; }

image=fig-void-glibc
want=$(sha256sum "$root/docker/Dockerfile" | cut -c1-16)
have=$(docker image inspect "$image" --format '{{index .Config.Labels "fig.dockerfile"}}' 2>/dev/null || true)
[ "$have" = "$want" ] || docker build -t "$image" --label "fig.dockerfile=$want" "$root/docker"

# (hole iso-fig :tags build) fig is built here and installed into the overlay; the image should take the release tarball, so the ISO ships the build everyone else gets.
# Lines, as the README's run list: oranger's libraries, the session, GL and Vulkan (lavapipe for
# QEMU), fig's defaults, actions.conf's tools, then the ISO's own apps.
PKGS="wayland libxkbcommon libinput libdrm pixman libglvnd libgbm lcms2 eudev-libudev libseat
	libdisplay-info libliftoff libxcb xcb-util-wm xcb-util-renderutil xorg-server-xwayland
	dbus elogind pipewire wireplumber xdg-utils procps-ng util-linux
	mesa-dri vulkan-loader mesa-vulkan-lavapipe mesa-vulkan-radeon mesa-vulkan-intel
	foot adwaita-icon-theme
	wlsunset wf-recorder grim slurp wl-clipboard
	micro swaylock dejavu-fonts-ttf Thunar firefox"
# (hole iso-dinit :tags build) the image currently boots Void's runit; fig system should use dinit as its service manager (user, 2026-11-23).
SERVICES="dbus"  # elogind starts on demand; the live initramfs adds agetty-ttyS0 for console=ttyS0
iso=fig-void-$(date +%Y%m%d)-x86_64.iso
mkdir -p "$root/iso/out"

# The container's /dev is fixed at start, so loop nodes are made up front. /fig is read-only, so the
# tree is copied to /tmp/fig without the host's build folders, whose glibc may be newer than Void's.
inner='
set -eu
for i in 0 1 2 3 4 5 6 7; do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
mkdir /tmp/fig
tar -C /fig --exclude=./.git --exclude=./iso/out --exclude=build -cf - . | tar -C /tmp/fig -xf -
cd /tmp/fig
./build.sh
cp -a iso/overlay /tmp/overlay
overlay=/tmp/overlay
DESTDIR=$overlay ./install.sh
# for testing in QEMU, which does not pass super through: mod is alt
mkdir -p /tmp/overlay/etc/skel/.config/oranger
sed "s/^  :mod super$/  :mod alt/" oranger/oranger.conf > /tmp/overlay/etc/skel/.config/oranger/oranger.conf
grep -q "^  :mod alt$" /tmp/overlay/etc/skel/.config/oranger/oranger.conf
cp -a vendor/void-mklive /tmp/mklive
cd /tmp/mklive
./mklive.sh -a x86_64 -c /cache -p "$PKGS" -S "$SERVICES" -I /tmp/overlay \
	-T fig -C "live.user=fig live.autologin console=tty0 console=ttyS0,115200" \
	-o /out/$ISO
chown "$HOST_UID:$HOST_GID" /out/$ISO
'

docker run --rm --privileged \
	-v "$root:/fig:ro" \
	-v "$root/iso/out:/out" \
	-v fig-void-cache:/cache \
	-e PKGS="$PKGS" -e SERVICES="$SERVICES" -e ISO="$iso" \
	-e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
	"$image" bash -c "$inner"

ls -lh "$root/iso/out/$iso"
