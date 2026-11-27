#!/bin/sh
# Builds libghostty-vt, build/pages, writes src/pages.odin from the src/pages/*.page files with it, then the
# terminal's and the display's C and build/figer. Run ./download-deps.sh and ../build.sh once first.
set -eu
cd "$(dirname "$0")"
mkdir -p build
# A baseline CPU, so a release runs on any x86_64, not only the builder's.
(cd vendor/ghostty && zig build -Demit-lib-vt -Doptimize=ReleaseFast -Dcpu=baseline)
odin build tools/pages -out:build/pages -vet -strict-style
build/pages src
clang -std=c23 -D_GNU_SOURCE -DGHOSTTY_STATIC -O2 -Wall -Wextra -I vendor/ghostty/include -c src/terminal.c -o build/terminal.o
ar rcs build/libterminal.a build/terminal.o
protocol=../vendor/wlroots/protocol/wlr-output-management-unstable-v1.xml
wayland-scanner client-header "$protocol" build/wlr-output-management-unstable-v1-client-protocol.h
wayland-scanner private-code "$protocol" build/wlr-output-management-unstable-v1-protocol.c
clang -std=c23 -O2 -Wall -Wextra -I build -c src/display.c -o build/display.o
clang -std=c23 -O2 -c build/wlr-output-management-unstable-v1-protocol.c -o build/display-protocol.o
ar rcs build/libdisplay.a build/display.o build/display-protocol.o
odin build src -out:build/figer -o:speed -vet -strict-style
