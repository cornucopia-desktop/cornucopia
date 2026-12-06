#!/bin/sh
# Builds build/bake, with libforms and libpiece.
set -eu
cd "$(dirname "$0")"
forms=../../vendor/forms/libforms/src
mkdir -p build
piece=../../libs/libpiece
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I$forms -I$piece/src bake.c $piece/build/libpiece.a $forms/../build/libforms.a -o build/bake
