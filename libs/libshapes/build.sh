#!/bin/sh
# Builds build/libshapes.a.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -c src/shapes.c -o build/shapes.o
ar rcs build/libshapes.a build/shapes.o
