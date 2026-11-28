#!/bin/sh
# Builds build/libbase16.a.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -c src/base16.c -o build/base16.o
ar rcs build/libbase16.a build/base16.o
