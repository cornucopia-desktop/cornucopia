#!/bin/sh
# Builds build/libforms.a, which the Odin binding src/forms.odin links.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -c src/forms.c -o build/forms.o
ar rcs build/libforms.a build/forms.o
