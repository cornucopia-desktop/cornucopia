#!/bin/sh
# Builds build/pages, writes src/pages.odin from the src/pages/*.page files with it, then the display's
# C and build/figer. Run ../build.sh once first, for the libs and libterminal.
set -eu
cd "$(dirname "$0")"
mkdir -p build
odin build tools/pages -out:build/pages -vet -strict-style -collection:libs=../libs
build/pages src
protocol=../vendor/wlroots/protocol/wlr-output-management-unstable-v1.xml
wayland-scanner client-header "$protocol" build/wlr-output-management-unstable-v1-client-protocol.h
wayland-scanner private-code "$protocol" build/wlr-output-management-unstable-v1-protocol.c
clang -std=c23 -O2 -Wall -Wextra -I build -c src/display.c -o build/display.o
clang -std=c23 -O2 -c build/wlr-output-management-unstable-v1-protocol.c -o build/display-protocol.o
ar rcs build/libdisplay.a build/display.o build/display-protocol.o
../tools/notices.sh build/NOTICES figer freetype go-mono microui stb bcdec ghostty flea raster-crates
odin build src -define:VERSION="$(cat VERSION)" -out:build/figer -o:speed -vet -strict-style -collection:libs=../libs
