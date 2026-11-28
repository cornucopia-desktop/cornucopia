#!/bin/sh
# Builds build/formjecter.
set -eu
cd "$(dirname "$0")"
libs=../figlibs
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I$libs/libforms/src src/formjecter.c $libs/libforms/src/forms.c -o build/formjecter
