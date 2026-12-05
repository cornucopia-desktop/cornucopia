#!/bin/sh
# notices.sh OUT PIECE LIBRARY...: OUT, what PIECE's --license prints: its license and where its source
# is, the license of each LIBRARY it bundles (a name below), then the GPLv3 text. Libraries whose license
# asks no notice in a binary (zlib: nanosvg, Odin's core) and cornucopia's own are not listed.
set -eu
out=$(realpath -m "$1")
piece=$2
shift 2
cd "$(dirname "$0")/.."

entry() {  # TITLE FILE
	printf '\n== %s ==\n\n' "$1"
	cat "$2"
}

{
	printf '%s: free software under the GNU General Public License, version 3, whose text is at the end.\n' "$piece"
	printf 'The source, with every library below, is at https://github.com/cornucopia-desktop/cornucopia at the\n'
	printf 'release tag this binary came from; ./download-deps.sh there fetches the libraries at their pins.\n'
	printf '\nBuilt in, each under its own license:\n'
	for library in "$@"; do
		case $library in
			freetype) entry "FreeType, under the FreeType License" vendor/sc2/vendor/freetype/docs/FTL.TXT ;;
			go-mono) entry "Go Mono, sc2's built-in font, under a BSD license" vendor/sc2/host/fonts/LICENSE ;;
			microui) entry "microui, under the MIT License" vendor/microui/LICENSE ;;
			stb) entry "stb, in the public domain or under the MIT License" vendor/stb/LICENSE ;;
			bcdec) entry "bcdec, by Sergii Kudlai, under the MIT License or the Unlicense" vendor/bcdec/LICENSE ;;
			kipp) entry "kipp, under the MIT License" vendor/kipp/LICENSE ;;
			wlroots) entry "wlroots, under the MIT License" vendor/wlroots/LICENSE ;;
			dwl)
				printf '\n== dwl, which oranger comes from, under the GPL, version 3 or later ==\n\n'
				sed '/^----/,$d' oranger/LICENSE
				entry "dwm, parts of dwl, under the MIT/X Consortium License" oranger/LICENSE.dwm
				entry "sway, parts of dwl, under the MIT License" oranger/LICENSE.sway
				entry "TinyWL, which dwl began from, under CC0" oranger/LICENSE.tinywl ;;
			wallpaper)
				printf '\n== the default wallpaper ==\n\n'
				printf 'A photo by Anastasiya Trefelova, https://www.pexels.com/photo/11065671/, turned, filtered and cut\n'
				printf 'to 16 colours; used under the Pexels license, https://www.pexels.com/license/.\n' ;;
			lua) entry "Lua, under the MIT License" "$(odin root)/vendor/lua/LICENSE" ;;
			helix) entry "helix, under the Mozilla Public License 2.0" pearuser/vendor/helix/LICENSE ;;
			hatchzip) entry "hatchzip, under the MIT License" pearuser/vendor/hatchzip/LICENSE-MIT ;;
			fff) entry "fff, under the MIT License" pearuser/vendor/fff/LICENSE ;;
			flea) entry "flea's 3D preview, ported into libraster, under the MIT License" libs/libraster/LICENSE-flea ;;
			ghostty) cat libs/libterminal/build/notices.txt ;;  # libterminal's build writes it
			crates) cat pearuser/build/crate-notices.txt ;;     # pearuser's build writes it
			raster-crates) cat libs/libraster/build/crate-notices.txt ;;  # libraster/models/build.sh writes it
			*) echo "notices.sh: no library $library" >&2; exit 1 ;;
		esac
	done
	printf '\n== GNU General Public License, version 3 ==\n\n'
	cat LICENSE
} >"$out"
