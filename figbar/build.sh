#!/bin/sh
# Builds build/figbar, and each popup in popups/ as build/figbar-NAME. Run ../build.sh once first:
# the popups link sc2's libsc2.a.
set -eu
cd "$(dirname "$0")"
mkdir -p build
odin build . -out:build/figbar -o:speed -vet -strict-style
for popup in calendar notifications tray-menu; do
	${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I../vendor/sc2/include -I../vendor/kipp -I../libforms \
		"popups/$popup.c" popups/popup.c ../vendor/kipp/kipp.c ../libforms/forms.c ../vendor/sc2/build/libsc2.a \
		-o "build/figbar-$popup"
done
