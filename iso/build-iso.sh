#!/bin/sh
# Builds a Void live ISO with void-mklive in the fig-void-glibc container, into iso/out/.
# oranger is built in the container and started on tty1; fig's packages do not exist yet.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ -f "$root/vendor/void-mklive/mklive.sh" ] || {
	echo "build-iso.sh: no vendor/void-mklive. Run ./download-deps.sh." >&2; exit 1; }

image=fig-void-glibc
want=$(sha256sum "$root/docker/Dockerfile" | cut -c1-16)
have=$(docker image inspect "$image" --format '{{index .Config.Labels "fig.dockerfile"}}' 2>/dev/null || true)
[ "$have" = "$want" ] || docker build -t "$image" --label "fig.dockerfile=$want" "$root/docker"

# (hole iso-fig :tags build) oranger built here and started on tty1 by .bash_profile; the image should take fig's packages and start fig-session.
PKGS="wlroots0.20 xcb-util-wm xorg-server-xwayland foot swaylock dbus elogind mesa-dri dejavu-fonts-ttf adwaita-icon-theme Thunar firefox"
# (hole iso-dinit :tags build) the image currently boots Void's runit; fig system should use dinit as its service manager (user, 2026-11-23).
SERVICES="dbus"  # elogind starts on demand; the live initramfs adds agetty-ttyS0 for console=ttyS0
iso=fig-void-$(date +%Y%m%d)-x86_64.iso
mkdir -p "$root/iso/out"

# The container's /dev is fixed at start, so loop nodes are made up front. oranger builds from the
# read-only /fig into /tmp; the overlay takes it and the base16 schemes its default config names.
inner='
set -eu
for i in 0 1 2 3 4 5 6 7; do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
make -s -C /fig/oranger BUILD=/tmp/oranger
cp -a /fig/iso/overlay /tmp/overlay
install -Dm755 /tmp/oranger/oranger /tmp/overlay/usr/bin/oranger
mkdir -p /tmp/overlay/usr/share/fig/base16
cp /fig/vendor/base16/*.yaml /tmp/overlay/usr/share/fig/base16/
# for testing in QEMU, which does not pass super through: mod is alt
mkdir -p /tmp/overlay/etc/skel/.config/oranger
sed "s/^  :mod super$/  :mod alt/" /fig/oranger/oranger.conf > /tmp/overlay/etc/skel/.config/oranger/oranger.conf
grep -q "^  :mod alt$" /tmp/overlay/etc/skel/.config/oranger/oranger.conf
cp -a /fig/vendor/void-mklive /tmp/mklive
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
