#!/bin/sh
# Builds build/libsc2fields.a, which the Odin binding in odin/ links.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -c fields.c -o build/fields.o
ar rcs build/libsc2fields.a build/fields.o
