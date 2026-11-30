#!/bin/sh
# Fills vendor/ from each repo at its pinned commit, and kippsrv from its release. A change to vendored code
# is made and pushed in its own repo, then its pin moves here. A repo that is not
# ours keeps its changes in patches/<name>/, applied in order.
set -eu
cd "$(dirname "$0")"

# vendor/<name>  repo  commit  path in the repo
pins='
sc2      https://github.com/cornucopia-desktop/sc2    ed1cfa0e2ff75e55f0fac1ec7684ab1f4a3f3f9f
forms    https://github.com/cornucopia-desktop/forms  f5b64d0eb9646b388e97d7a7fd496acdf7e887fc
uni      https://github.com/ItsNotPaths/oket     f1bf40b798108af16040432e2a6fab1472620827  src/uni
toml     https://github.com/ItsNotPaths/oket     f1bf40b798108af16040432e2a6fab1472620827  src/toml
kipp     https://github.com/ItsNotPaths/kipp     2c0e3f3be8e6d4dae18b4d63b1855d8e57c0dcf2
microui  https://github.com/odin-lang/Odin       84bc3fc2100b0f7880a3af37f71bccdcda41c6f9  vendor/microui
void-mklive  https://github.com/void-linux/void-mklive  3aa194bdea9c83de0b5d78fb889a88f000a44fab
dinit-void   https://github.com/cornucopia-desktop/dinit-void   6f34ba913015f0de5e724b804834a6e0913fb892
base16   https://github.com/tinted-theming/schemes  dc265204c014922f11e2cbea72b8fc40aba4f8ee  base16
nanosvg  https://github.com/memononen/nanosvg       239e102ec2c691f2902e20ace2ed36ee4a35cfe6  src
stb      https://github.com/nothings/stb            6b5799bae8a1fe3792691ef4b72ae26434c3e799
wlroots  https://gitlab.freedesktop.org/wlroots/wlroots.git  d783533489e1f75d6886c2ab5c5960090ef268f8
'

clones=$(mktemp -d)
trap 'rm -rf "$clones"' EXIT

echo "$pins" | while read -r name repo commit path; do
	[ -n "$name" ] || continue
	git clone -q --bare --filter=blob:none "$repo" "$clones/$name"
	git -C "$clones/$name" archive -o "$clones/$name.tar" "$commit:${path:-}"
	rm -rf "vendor/$name"
	mkdir -p "vendor/$name"
	tar -x -f "$clones/$name.tar" -C "vendor/$name"
	# A sub-path with no license of its own goes under the repo's.
	if [ -n "${path:-}" ] && [ ! -e "vendor/$name/LICENSE" ]; then
		for license in LICENSE LICENSE.md LICENSE.txt COPYING; do
			if git -C "$clones/$name" cat-file -e "$commit:$license" 2>/dev/null; then
				git -C "$clones/$name" show "$commit:$license" >"vendor/$name/LICENSE"
				break
			fi
		done
	fi
	for change in patches/"$name"/*.patch; do
		if [ -e "$change" ]; then patch -s -p1 -d "vendor/$name" < "$change"; fi
	done
	# A repo that fills its own vendor/, as sc2 does, fills it here too.
	if [ -e "vendor/$name/download-deps.sh" ]; then "vendor/$name/download-deps.sh" </dev/null; fi
	echo "vendor/$name  $commit"
done

# Built programs, from a GitHub release. `vendor/kippsrv/bin/kippsrv --install` installs it.
# (hole kippsrv-release :tags (build pre-release) :sev gap) 2.2.0 predates kippsrv's GPLv3, --license and --readme (kippsrv af3f894); a release of it should be cut and pinned here.
kippsrv=2.2.0
rm -rf vendor/kippsrv
mkdir -p vendor/kippsrv
curl -fsSL "https://github.com/ItsNotPaths/kippsrv/releases/download/$kippsrv/kippsrv-$kippsrv-linux-x86_64.tar.gz" |
	tar -xz -C vendor/kippsrv
echo "vendor/kippsrv  $kippsrv"

# Fonts: Nerd Fonts' IosevkaTerm, Mono for the cell grid. Its archive holds 81 faces; these four
# are the ones a terminal draws.
nerd=v3.5.1
rm -rf vendor/fonts
mkdir -p vendor/fonts
curl -fsSL -o "$clones/iosevka.tar.xz" "https://github.com/ryanoasis/nerd-fonts/releases/download/$nerd/IosevkaTerm.tar.xz"
tar -xJf "$clones/iosevka.tar.xz" -C vendor/fonts IosevkaTermNerdFontMono-Regular.ttf IosevkaTermNerdFontMono-Bold.ttf \
	IosevkaTermNerdFontMono-Italic.ttf IosevkaTermNerdFontMono-BoldItalic.ttf LICENSE.md
echo "vendor/fonts  IosevkaTerm $nerd"

# A piece with foreign deps of its own fills its own vendor/.
libs/libterminal/download-deps.sh
pearuser/download-deps.sh
