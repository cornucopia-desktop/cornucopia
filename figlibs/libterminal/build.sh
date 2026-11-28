#!/bin/sh
# Builds libghostty-vt and build/libterminal.a, which the Odin binding src/terminal.odin links.
# Run ./download-deps.sh once first.
set -eu
cd "$(dirname "$0")"
mkdir -p build
# A baseline CPU, so a release runs on any x86_64, not only the builder's.
(cd vendor/ghostty && zig build -Demit-lib-vt -Doptimize=ReleaseFast -Dcpu=baseline)
clang -std=c23 -D_GNU_SOURCE -DGHOSTTY_STATIC -O2 -Wall -Wextra -I vendor/ghostty/include -c src/terminal.c -o build/terminal.o
ar rcs build/libterminal.a build/terminal.o
