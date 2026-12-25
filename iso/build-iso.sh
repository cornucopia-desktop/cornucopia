#!/bin/sh
# Builds a Void live ISO with void-mklive in the cornucopia-void-glibc container, into iso/out/.
# The image boots dinit-void in place of Void's runit. cornucopia goes into the overlay from a release
# tarball, or from this tree built the same way; tty1 starts cornucopia-session.
#     build-iso.sh --release X.Y.Z [--test]    the release's tarball, from GitHub
#     build-iso.sh --tree [--test]             this tree, built and installed in the container
# --test makes an image for QEMU: mod is alt, mod+g saves the screen, a serial console, the shares of
# run-qemu.sh and tests/iso, and fast compression. Never publish one.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
usage() {
	echo "usage: build-iso.sh (--release X.Y.Z | --tree) [--test]" >&2
	exit 1
}
mkdir -p "$root/iso/out"
case "${1:-}" in
	--release)
		version=${2:-}
		[ -n "$version" ] || usage
		tarball=cornucopia-$version-linux-x86_64.tar.gz
		# gh, not curl: it also reads a private repo's releases.
		[ -f "$root/iso/out/$tarball" ] || gh release download "$version" -R cornucopia-desktop/cornucopia \
			-p "$tarball" -D "$root/iso/out"
		# The release's own oranger.conf, for the QEMU copy below.
		git -C "$root" fetch -q origin tag "$version"
		git -C "$root" show "$version:oranger/src/oranger.conf" > "$root/iso/out/oranger-$version.conf"
		source=release
		shift 2 ;;
	--tree)
		source=tree
		shift ;;
	*) usage ;;
esac
test=no
name=cornucopia
case "$*" in
	"") ;;
	--test)
		test=yes
		name=cornucopia-test ;;
	*) usage ;;
esac
[ -f "$root/vendor/void-mklive/mklive.sh" ] || {
	echo "build-iso.sh: no vendor/void-mklive. Run ./download-deps.sh." >&2; exit 1; }

# Ladybird's newest release, unpinned as Void's packages are: its old ones are soon deleted. The Ubuntu
# 24.04 package carries its own Qt, and its glibc is older than Void's.
ladybird=$(curl -fsSL https://download.ladybird.org/releases.json | jq -er '.releases[0].downloads[]
	| select(.name | endswith("~ubuntu24.04_amd64.deb")) | "\(.name) \(.url) \(.sha256)"') || {
	echo "build-iso.sh: no Ladybird package in its releases.json" >&2; exit 1; }
read -r ladybird_deb ladybird_url ladybird_sha256 <<END
$ladybird
END
[ -f "$root/iso/out/$ladybird_deb" ] || curl -fsSL -o "$root/iso/out/$ladybird_deb" "$ladybird_url"
echo "$ladybird_sha256  $root/iso/out/$ladybird_deb" | sha256sum -c - || {
	rm -f "$root/iso/out/$ladybird_deb"; exit 1; }

image=cornucopia-void-glibc
want=$(sha256sum "$root/docker/Dockerfile" | cut -c1-16)
have=$(docker image inspect "$image" --format '{{index .Config.Labels "cornucopia.dockerfile"}}' 2>/dev/null || true)
[ "$have" = "$want" ] || docker build -t "$image" --label "cornucopia.dockerfile=$want" "$root/docker"

# Lines, as the README's run list: oranger's libraries, the session, GL and Vulkan (lavapipe for
# QEMU), cornucopia's defaults, actions.conf's tools and ddcutil, figer's homes' tools, the ISO's own
# apps, what Ladybird needs beyond those, command line tools, compilers and build tools, the headers
# docker/Dockerfile builds cornucopia with, then what cornucopia-install runs and Intel's microcode.
# base-system brings the other firmware.
# (hole iso-i2c-dev :tags (build post-release-feature) :sev gap) ddcutil ships, but nothing loads i2c-dev and its udev rule's uaccess is unchecked under elogind, so DDC/CI finds no monitor.
PKGS="wayland libxkbcommon libinput libdrm pixman libglvnd libgbm lcms2 eudev-libudev libseat
	libdisplay-info libliftoff pam libxcb xcb-util-wm xcb-util-renderutil xorg-server-xwayland
	dinit dbus elogind pipewire wireplumber xdg-utils procps-ng util-linux curl
	xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-gtk
	mesa-dri vulkan-loader mesa-vulkan-lavapipe mesa-vulkan-radeon mesa-vulkan-intel mesa-vulkan-nouveau
	foot adwaita-icon-theme hicolor-icon-theme
	wf-recorder grim slurp wl-clipboard ddcutil
	pulseaudio-utils upower power-profiles-daemon bluez NetworkManager udisks2
	swayidle dejavu-fonts-ttf noto-fonts-emoji xdg-user-dirs
	mpv mpv-mpris zathura zathura-pdf-mupdf helix yazi firefox mise git github-cli btop
	libatomic liberation-fonts-ttf
	socat wget rsync jq ripgrep fd fzf tmux zip unzip 7zip tree lsof strace psmisc
	bind-utils openbsd-netcat mtr man-pages-devel bash-completion
	base-devel clang llvm meson ninja cmake gdb shaderc
	wlroots0.20-devel wayland-devel wayland-protocols libxkbcommon-devel libinput-devel
	libxcb-devel xcb-util-wm-devel hwids Vulkan-Headers vulkan-loader-devel pam-devel
	cryptsetup btrfs-progs dosfstools grub-x86_64-efi void-repo-nonfree intel-ucode"
# (hole iso-dkms-drivers :tags (distro post-release-feature) :sev gap) no out-of-tree driver ships or installs: the installer should find hardware that needs one (NVIDIA first), as omarchy does, and add its dkms package with the kernel headers.
# (hole iso-toolchains :tags (build distro post-release-feature) :sev gap) an installed system cannot build cornucopia: it has mise but not docker/Dockerfile's odin, zig, rust and cargo-about.
# (hole iso-publish :tags (distro pre-release) :sev gap) release.yml builds no ISO; it is built by hand, and nothing uploads it or writes its checksum.
# (hole iso-ladybird-update :tags (distro pre-release) :sev gap) Ladybird is in the image as files, not as an xbps package, so an installed system never gets its security fixes, which come weekly.
# (hole iso-cornucopia-update :tags (distro post-release-feature) :sev gap) cornucopia is in the image as files, not as an xbps package, so an installed system updates Void but never cornucopia.
iso=$name-void-d$(cat "$root/iso/VERSION")-$(date +%Y%m%d)-x86_64.iso

# The container's /dev is fixed at start, so loop nodes are made up front. /cornucopia is read-only, so the
# tree is copied to /tmp/cornucopia without the host's build folders, whose glibc may be newer than Void's,
# nor cargo's target/, whose build scripts carry the host's paths.
inner='
set -eu
for i in 0 1 2 3 4 5 6 7; do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
mkdir /tmp/cornucopia
tar -C /cornucopia --no-wildcards-match-slash --exclude=./.git --exclude=./iso/out --exclude="./*/build" --exclude="./vendor/*/build" --exclude="./*/*/target" \
	-cf - . | tar -C /tmp/cornucopia -xf -
cd /tmp/cornucopia
# dinit-void first, so the overlay rc.local replaces its own.
DESTDIR=/tmp/overlay vendor/dinit-void/build.sh
cp -a iso/overlay/. /tmp/overlay/
# Void has no xdg-terminal-exec; the DE names it as a dependency, so the ISO ships the pin.
install -Dm755 vendor/xdg-terminal-exec/xdg-terminal-exec -t /tmp/overlay/usr/bin
install -Dm644 vendor/xdg-terminal-exec/xdg-terminals.list -t /tmp/overlay/usr/share/xdg-terminal-exec
install -Dm644 vendor/xdg-terminal-exec/LICENSE -t /tmp/overlay/usr/share/licenses/xdg-terminal-exec
ar p "/out/$LADYBIRD_DEB" data.tar.xz | tar -C /tmp/overlay -xJf -
if [ "$SOURCE" = tree ]; then
	./build.sh
	DESTDIR=/tmp/overlay ./install.sh
	conf=oranger/src/oranger.conf
else
	tar -C /tmp/overlay -xzf "/out/$TARBALL"
	conf="/out/oranger-$VERSION.conf"
fi
mkdir -p /tmp/overlay/etc/skel/Projects
sed -i "s/^#FONT=.*/FONT=cornucopia/" /tmp/overlay/etc/rc.conf
grep -q "^FONT=cornucopia$" /tmp/overlay/etc/rc.conf
look=$(cat /tmp/overlay/usr/share/cornucopia/boot.cmdline)
squashfs=xz
initramfs=xz
console=console=tty0
if [ "$TEST" = yes ]; then
	squashfs=gzip
	initramfs=gzip
	console="console=tty0 console=ttyS0,115200"
	cp -a iso/overlay-test/. /tmp/overlay/
	# QEMU does not pass super through: mod is alt
	mkdir -p /tmp/overlay/etc/skel/.config/oranger
	sed "s/^  :mod super$/  :mod alt/" "$conf" > /tmp/overlay/etc/skel/.config/oranger/oranger.conf
	grep -q "^  :mod alt$" /tmp/overlay/etc/skel/.config/oranger/oranger.conf
	# website shots: mod+g saves the whole screen to ~/Pictures, which run-qemu.sh --save shares
	echo "(bind :keys \"mod+g\" (:action screenshot-screen))" >> /tmp/overlay/etc/skel/.config/oranger/oranger.conf
fi
cp -a vendor/void-mklive /tmp/mklive
cd /tmp/mklive
# dinit-void enables dbus, elogind and the gettys, the serial one from console=; the overlay adds
# adds the services the figer homes need, in usr/lib/dinit.d, and enables them in etc/dinit.d/boot.d,
# where dinitctl disable can turn them off.
./mklive.sh -a x86_64 -c /cache -s "$squashfs" -i "$initramfs" \
	-r https://repo-default.voidlinux.org/current/nonfree -p "$PKGS" -g runit-void -I /tmp/overlay \
	-T cornucopia -C "live.user=cornucopia live.autologin $look $console" \
	-o /out/$ISO
chown "$HOST_UID:$HOST_GID" /out/$ISO
'

docker run --rm --privileged \
	-v "$root:/cornucopia:ro" \
	-v "$root/iso/out:/out" \
	-v cornucopia-void-cache:/cache \
	-e PKGS="$PKGS" -e ISO="$iso" \
	-e SOURCE="$source" -e TEST="$test" -e TARBALL="${tarball:-}" -e VERSION="${version:-}" \
	-e LADYBIRD_DEB="$ladybird_deb" \
	-e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
	"$image" bash -c "$inner"

ls -lh "$root/iso/out/$iso"
