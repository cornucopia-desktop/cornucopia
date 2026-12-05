#!/bin/sh
# Builds build/libraster.a, with vendored stb_image, nanosvg and bcdec; their warnings stay quiet as system headers.
set -eu
cd "$(dirname "$0")"
mkdir -p build
for name in icons path image dds stack; do
    ${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -isystem ../../vendor/stb -isystem ../../vendor/nanosvg -isystem ../../vendor/bcdec \
        -c src/$name.c -o build/$name.o
done
rm -f build/libraster.a
ar rcs build/libraster.a build/icons.o build/path.o build/image.o build/dds.o build/stack.o
