#!/bin/sh
# Builds build/bake, with libforms.
set -eu
cd "$(dirname "$0")"
forms=../../vendor/forms/libforms/src
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I$forms bake.c $forms/../build/libforms.a -o build/bake
