#!/bin/sh
# Builds a Void live ISO with void-mklive in the fig-void-glibc container, into iso/out/.
# oranger, sc2host, figbar and formjecter are built in the container; tty1 starts fig-session. fig's packages do not exist yet.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ -f "$root/vendor/void-mklive/mklive.sh" ] || {
	echo "build-iso.sh: no vendor/void-mklive. Run ./download-deps.sh." >&2; exit 1; }

# (hole build-floor :tags build) fig is built in this Void image, whose glibc is newer than most distros'; it should be built in a Debian 12 image (glibc 2.36, user 2026-11-25), with a newer clang for C23 and an Odin that runs on that glibc. This image keeps mklive and xbps-create.
image=fig-void-glibc
want=$(sha256sum "$root/docker/Dockerfile" | cut -c1-16)
have=$(docker image inspect "$image" --format '{{index .Config.Labels "fig.dockerfile"}}' 2>/dev/null || true)
[ "$have" = "$want" ] || docker build -t "$image" --label "fig.dockerfile=$want" "$root/docker"

# (hole iso-fig :tags build :needs xbps-package) oranger, sc2host, figbar and formjecter are built here and copied into the overlay; the image should take fig's packages.
# Lines: session, sc2host's Vulkan (lavapipe for QEMU), actions.conf's tools, apps.
# (hole deps-list :tags build) Void names in one list; the runtime deps and actions.conf's tools should be listed by role for the package and the README. Apps and lavapipe stay the ISO's.
PKGS="wlroots0.20 xcb-util-wm xorg-server-xwayland dbus elogind mesa-dri pipewire wireplumber
	vulkan-loader mesa-vulkan-lavapipe mesa-vulkan-radeon mesa-vulkan-intel
	wlsunset wf-recorder grim slurp wl-clipboard
	foot micro swaylock dejavu-fonts-ttf adwaita-icon-theme Thunar firefox"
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
