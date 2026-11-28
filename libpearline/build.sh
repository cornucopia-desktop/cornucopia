#!/bin/sh
# Builds build/libpearline.a, which the Odin binding src/pearline.odin links. Lua comes from the
# host: Odin's vendor:lua/5.4 for an Odin host.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I"$(odin root)/vendor/lua/5.4/include" \
	-c src/pearline.c -o build/pearline.o
ar rcs build/libpearline.a build/pearline.o
