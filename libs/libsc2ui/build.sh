#!/bin/sh
# Builds build/libsc2ui.a: glyph.c with the FreeType objects vendored sc2's own build compiles,
# so FreeType is built once, and sc2's uri_list.c. Run vendor/sc2/build.sh first.
set -eu
cd "$(dirname "$0")"
sc2=../../vendor/sc2
mkdir -p build
${CC:-clang} -std=c23 -O2 -Wall -Wextra -I "$sc2/vendor/freetype/include" --embed-dir="$sc2/host/fonts" -c src/glyph.c -o build/glyph.o
${CC:-clang} -std=c23 -O2 -Wall -Wextra -c "$sc2/host/uri_list.c" -o build/uri_list.o
freetype=""
for name in ftsystem ftinit ftdebug ftbase ftbitmap ftsynth ftmm ftgzip sfnt truetype cff psaux psnames \
    pshinter autofit smooth; do
    freetype="$freetype $sc2/build/objects/$name.o"
done
rm -f build/libsc2ui.a
ar rcs build/libsc2ui.a build/glyph.o build/uri_list.o $freetype
