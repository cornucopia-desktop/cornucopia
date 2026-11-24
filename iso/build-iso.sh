#!/bin/sh
# Builds a Void live ISO with void-mklive in the fig-void-glibc container, into iso/out/.
# Plain sway for now, to prove the build path before fig's own packages exist.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ -f "$root/vendor/void-mklive/mklive.sh" ] || {
	echo "build-iso.sh: no vendor/void-mklive. Run ./download-deps.sh." >&2; exit 1; }

image=fig-void-glibc
want=$(sha256sum "$root/docker/Dockerfile" | cut -c1-16)
have=$(docker image inspect "$image" --format '{{index .Config.Labels "fig.dockerfile"}}' 2>/dev/null || true)
[ "$have" = "$want" ] || docker build -t "$image" --label "fig.dockerfile=$want" "$root/docker"

# (hole iso-fig :tags build) plain sway; the image should take fig's packages and start fig-session on tty1.
PKGS="sway foot swaylock dbus elogind mesa-dri dejavu-fonts-ttf"
# (hole iso-dinit :tags build) the image currently boots Void's runit; fig system should use dinit as its service manager (user, 2026-11-23).
SERVICES="dbus"  # elogind starts on demand; the live initramfs adds agetty-ttyS0 for console=ttyS0
iso=fig-void-$(date +%Y%m%d)-x86_64.iso
mkdir -p "$root/iso/out"

# The container's /dev is fixed at start, so loop nodes are made up front.
inner='
set -eu
for i in 0 1 2 3 4 5 6 7; do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
cp -a /fig/vendor/void-mklive /tmp/mklive
cd /tmp/mklive
./mklive.sh -a x86_64 -c /cache -p "$PKGS" -S "$SERVICES" -I /fig/iso/overlay \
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
