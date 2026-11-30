#!/bin/sh
# Builds libghostty-vt and build/libterminal.a, which the Odin binding src/terminal.odin links.
# Run ./download-deps.sh once first.
set -eu
cd "$(dirname "$0")"
mkdir -p build
# A baseline CPU, so a release runs on any x86_64, not only the builder's.
(cd vendor/ghostty && zig build -Demit-lib-vt -Doptimize=ReleaseFast -Dcpu=baseline)

# build/notices.txt: the licenses of libghostty-vt and of the packages it links, for the notices of each
# piece that bundles it. Of a dual license, the shorter.
cache=$(zig env | sed -n 's/^ *\.global_cache_dir = "\(.*\)",$/\1/p')
zon_hash() {  # ZON NAME: the hash of dependency NAME in ZON
	sed -n "/^ *\.$2 = \.{/,/}/s/.*\.hash = \"\([^\"]*\)\".*/\1/p" "$1"
}
package_file() {  # HASH FILE: FILE in zig's copy of package HASH
	if [ -d "$cache/p/$1" ]; then cat "$cache/p/$1/$2"; else tar -xzOf "$cache/p/$1.tar.gz" "$1/$2"; fi
}
entry() {  # TITLE
	printf '\n== %s ==\n\n' "$1"
}
ghostty=vendor/ghostty
uucode=$(zon_hash $ghostty/build.zig.zon uucode)
wuffs=$(zon_hash $ghostty/pkg/wuffs/build.zig.zon wuffs)
highway=$(zon_hash $ghostty/pkg/highway/build.zig.zon highway)
{
	entry "libghostty-vt, from Ghostty, under the MIT License"; cat $ghostty/LICENSE
	entry "simdutf, under the MIT License"; cat $ghostty/pkg/simdutf/vendor/LICENSE-MIT
	entry "uucode, under the MIT License"; package_file "$uucode" LICENSE.md
	# zig's copy of uucode leaves out the licenses/ its LICENSE.md names; these are from its repo at the pin.
	entry "uucode's UTF-8 decoder, by Bjoern Hoehrmann"; cat licenses/uucode-LICENSE_Bjoern_Hoehrmann
	entry "the Unicode data in uucode, under the Unicode License"; cat licenses/uucode-LICENSE_unicode
	entry "wuffs, under the MIT License"; package_file "$wuffs" LICENSE-MIT
	entry "highway, under the BSD 3-Clause License"; package_file "$highway" LICENSE-BSD3
} >build/notices.txt

clang -std=c23 -D_GNU_SOURCE -DGHOSTTY_STATIC -O2 -Wall -Wextra -I vendor/ghostty/include -c src/terminal.c -o build/terminal.o
ar rcs build/libterminal.a build/terminal.o
