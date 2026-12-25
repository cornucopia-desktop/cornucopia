#!/bin/sh
# Installs what build.sh built into $DESTDIR/usr. Always /usr: cornucopia's configs name /usr/share paths.
set -eu
cd "$(dirname "$0")"
root="${DESTDIR:-}/usr"

install -Dm755 -s oranger/build/oranger vendor/sc2/build/sc2 \
	currant/build/currant figer/build/figer pearuser/build/pearuser pome/build/pome vendor/forms/formjecter/build/formjecter \
	vendor/kippsrv/bin/kippsrv vendor/kippsrv/bin/kippbus \
	-t "$root/bin"
install -Dm755 session/cornucopia-session session/cornucopia-startup session/cornucopia-autostart session/cornucopia-weather session/cornucopia-brightness \
	-t "$root/bin"
install -Dm755 -s console/build/ttylock -t "$root/libexec/cornucopia"
install -Dm644 console/build/cornucopia.psf -t "$root/share/kbd/consolefonts"
install -Dm644 console/build/boot.cmdline -t "$root/share/cornucopia"
install -Dm755 console/dracut/module-setup.sh -t "$root/lib/dracut/modules.d/75cornucopia"
install -Dm644 console/dracut/ask.sh -t "$root/lib/dracut/modules.d/75cornucopia"
install -Dm644 oranger/src/oranger.1 -t "$root/share/man/man1"
install -Dm644 session/cornucopia.desktop -t "$root/share/wayland-sessions"
install -Dm644 vendor/sc2/host/sc2.desktop pearuser/src/pearuser.desktop pome/src/pome.desktop -t "$root/share/applications"
# Named by app_id, as icon lookups take them.
for logo in currant:currant figer:fig oranger:orange pearuser:pear pome:apple; do
	install -Dm644 "assets/${logo#*:}-logo.svg" "$root/share/icons/hicolor/scalable/apps/${logo%:*}.svg"
done
install -Dm644 vendor/sc2/assets/sc2-logo.svg "$root/share/icons/hicolor/scalable/apps/sc2.svg"
install -Dm644 session/cornucopia-portals.conf -t "$root/share/xdg-desktop-portal"
install -Dm644 session/cornucopia-xdg-terminals.list -t "$root/share/xdg-terminal-exec"
install -Dm644 global.conf actions.conf oranger/src/oranger.conf session/foot.ini session/sc2.conf session/formjecter.conf session/weather-cornucopia.lua session/fontconfig-cornucopia.conf \
	session/helix.toml session/yazi.toml -t "$root/share/cornucopia"
install -Dm644 vendor/base16/*.yaml -t "$root/share/cornucopia/base16"
install -Dm644 vendor/fonts/*.ttf -t "$root/share/fonts/TTF"
# What is no binary carries its license here; each binary prints its own with --license.
install -Dm644 LICENSE "$root/share/licenses/cornucopia/LICENSE"
install -Dm644 vendor/fonts/LICENSE.md "$root/share/licenses/cornucopia/IosevkaTerm-Nerd-Font.md"
install -Dm644 vendor/base16/LICENSE "$root/share/licenses/cornucopia/base16-schemes"
cp -R session/service "$root/share/cornucopia/"
# Only the kippsrv sources cornucopia reads; its other shipped ones poll tools cornucopia does not need.
install -Dm644 vendor/kippsrv/share/kippsrv/sources.d/tray-snw.lua oranger/src/wm-oranger.lua figer/src/figer.lua \
	session/brightness-cornucopia.lua session/battery-cornucopia.lua vendor/kippsrv/share/kippsrv/sources.d/filechooser-fdo.lua pearuser/src/filechooser-pearuser.lua \
	-t "$root/share/kippsrv/sources.d"
install -Dm644 vendor/kippsrv/share/xdg-desktop-portal/portals/kippbus.portal -t "$root/share/xdg-desktop-portal/portals"
