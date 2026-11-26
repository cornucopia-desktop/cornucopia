#!/bin/sh
# Builds build/formjecter.
set -eu
cd "$(dirname "$0")"
mkdir -p build
${CC:-clang} -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -I../libforms/src src/formjecter.c ../libforms/src/forms.c -o build/formjecter
