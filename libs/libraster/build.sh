#!/bin/sh
# Builds build/libraster.a, with vendored stb_image, nanosvg, bcdec and libmd's md5.c; their warnings stay quiet as
# system headers.
# A program that links it links libpiece and libforms too.
set -eu
cd "$(dirname "$0")"
mkdir -p build
for name in icon type thumbnail image dds stack model shape draw thumbnail_model; do
    ${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -isystem ../../vendor/stb -isystem ../../vendor/nanosvg -isystem ../../vendor/bcdec \
        -isystem ../../vendor/libmd/include -I../../vendor/forms/libforms/src -I../libpiece/src -c src/$name.c -o build/$name.o
done
: > build/config.h  # md5.c includes one; it needs nothing from it
${CC:-clang} -std=c23 -O2 -Wall -Wextra -isystem ../../vendor/libmd/include -Ibuild -c ../../vendor/libmd/src/md5.c -o build/md5.o
rm -f build/libraster.a
ar rcs build/libraster.a build/icon.o build/type.o build/thumbnail.o build/image.o build/dds.o build/stack.o build/model.o build/shape.o build/draw.o build/thumbnail_model.o build/md5.o
