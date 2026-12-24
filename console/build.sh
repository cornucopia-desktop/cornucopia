#!/bin/sh
# Builds the text console's look into build/, in global.conf's theme: ttylock, the console font, and
# boot.cmdline, the kernel's parameters.
set -eu
cd "$(dirname "$0")"
cc=${CC:-clang}
height=32  # a cell of the console font, in pixels
scheme=../vendor/base16/$(sed -n 's|^ *:theme ".*/\(.*\)"$|\1|p' ../global.conf)
[ -f "$scheme" ] || { echo "console: no scheme $scheme, from global.conf's :theme" >&2; exit 1; }
mkdir -p build

# color SLOT: a base16 slot as rrggbb.
color() { sed -n "s/^ *base$1: *\"#\(......\)\".*/\1/p" "$scheme"; }
{
	echo "static const char *const palette[16] = {"
	for slot in 00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F; do echo "    \"$(color $slot)\","; done
	echo "};"
} > build/palette.h
[ "$(grep -c '"[0-9A-Fa-f]\{6\}"' build/palette.h)" = 16 ] || { echo "console: $scheme lacks a color" >&2; exit 1; }

# The 16 console colors, as terminals take them from base16. Each parameter is one channel of all 16.
channel() {
	list=
	for slot in 00 08 0B 0A 0D 0E 0C 05 03 08 0B 0A 0D 0E 0C 07; do
		list="$list,0x$(color $slot | cut -c "$1")"
	done
	echo "${list#,}"
}
echo "quiet loglevel=3 rd.vconsole.font=cornucopia vt.default_red=$(channel 1-2) vt.default_grn=$(channel 3-4) vt.default_blu=$(channel 5-6)" > build/boot.cmdline

$cc -std=c23 -O2 -Wall -Wextra -isystem ../vendor/stb src/bakefont.c -lm -o build/bakefont
build/bakefont ../vendor/fonts/IosevkaTermNerdFontMono-Regular.ttf "$height" build/cornucopia.psf
$cc -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -Ibuild -I../libs/liblock/src src/ttylock.c ../libs/liblock/build/liblock.a -lpam -o build/ttylock
