#!/bin/sh
# Builds src/bar/ as build/figshell-bar, and each popup in src/popups/ as build/figshell-NAME.
# Run ../build.sh once first: the popups link sc2's libsc2.a.
set -eu
cd "$(dirname "$0")"
mkdir -p build
odin build src/bar -out:build/figshell-bar -o:speed -vet -strict-style -collection:figlibs=../figlibs
for popup in calendar notifications tray-menu weather; do
	${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I../vendor/sc2/include -I../vendor/kipp \
		"src/popups/$popup.c" src/popups/popup.c ../vendor/kipp/kipp.c ../vendor/sc2/build/libsc2.a \
		-o "build/figshell-$popup"
done
