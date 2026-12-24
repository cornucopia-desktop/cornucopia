#!/bin/sh
# Builds build/liblock.a; a program that links it links libpam too.
set -eu
cd "$(dirname "$0")"
cc=${CC:-clang}
if ! echo '#include <security/pam_appl.h>' | $cc -E -x c - >/dev/null 2>&1; then
	echo "liblock: no security/pam_appl.h. Install PAM's development package (Void: pam-devel)." >&2
	exit 1
fi
mkdir -p build
$cc -std=c23 -D_GNU_SOURCE -O2 -Wall -Wextra -c src/lock.c -o build/lock.o
rm -f build/liblock.a
ar rcs build/liblock.a build/lock.o
