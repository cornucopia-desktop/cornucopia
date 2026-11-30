#!/bin/sh
# Installs what build.sh built into $DESTDIR/usr. Always /usr: fig's configs name /usr/share paths.
set -eu
cd "$(dirname "$0")"
root="${DESTDIR:-}/usr"

install -Dm755 oranger/build/oranger vendor/sc2/build/sc2 \
	figshell/build/figshell-bar figshell/build/figshell-calendar figshell/build/figshell-notifications \
	figshell/build/figshell-tray-menu figshell/build/figshell-weather figer/build/figer vendor/forms/formjecter/build/formjecter \
	vendor/kippsrv/bin/kippsrv vendor/kippsrv/bin/kippbus \
	session/fig-session session/fig-startup session/fig-autostart session/fig-weather session/fig-brightness \
	-t "$root/bin"
install -Dm644 oranger/src/oranger.1 -t "$root/share/man/man1"
install -Dm644 session/fig.desktop -t "$root/share/wayland-sessions"
install -Dm644 global.conf actions.conf session/foot.ini session/sc2.conf session/formjecter.conf session/weather-fig.lua -t "$root/share/fig"
install -Dm644 vendor/base16/*.yaml -t "$root/share/fig/base16"
install -Dm644 vendor/fonts/*.ttf -t "$root/share/fonts/TTF"
cp -R session/service "$root/share/fig/"
# Only the kippsrv sources fig reads; its other shipped ones poll tools fig does not need.
install -Dm644 vendor/kippsrv/share/kippsrv/sources.d/tray-snw.lua oranger/src/wm-oranger.lua session/brightness-fig.lua \
	-t "$root/share/kippsrv/sources.d"
