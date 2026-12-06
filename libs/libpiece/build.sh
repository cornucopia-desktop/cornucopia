#!/bin/sh
# Builds build/libpiece.a; a program that links it links libforms too.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I../../vendor/forms/libforms/src -c src/piece.c -o build/piece.o
rm -f build/libpiece.a
ar rcs build/libpiece.a build/piece.o
