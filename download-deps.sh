#!/bin/sh
# Fills vendor/ from each repo at its pinned commit. A change to vendored code
# is made and pushed in its own repo, then its pin moves here. A repo that is not
# ours keeps its changes in patches/<name>/, applied in order.
set -eu
cd "$(dirname "$0")"

# vendor/<name>  repo  commit  path in the repo
pins='
sc2      https://github.com/ItsNotPaths/sc2      5c70a75731e0e36fb4351b3dce5146da8857b7b1
kippsrv  https://github.com/ItsNotPaths/kippsrv  dccf0d702d317c99c9de5b6a4de44d384d9c3eb8
cl       https://github.com/ItsNotPaths/oket     f1bf40b798108af16040432e2a6fab1472620827  src/cl
uni      https://github.com/ItsNotPaths/oket     f1bf40b798108af16040432e2a6fab1472620827  src/uni
toml     https://github.com/ItsNotPaths/oket     f1bf40b798108af16040432e2a6fab1472620827  src/toml
helix-themes  https://github.com/helix-editor/helix  a05c151bb6e8e9c65ec390b0ae2afe7a5efd619b  runtime/themes
kipp     https://github.com/ItsNotPaths/kipp     b636b21b3779e036c8da20335e93b7cc9f885d7f
microui  https://github.com/odin-lang/Odin       84bc3fc2100b0f7880a3af37f71bccdcda41c6f9  vendor/microui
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
	for change in patches/"$name"/*.patch; do
		if [ -e "$change" ]; then patch -s -p1 -d "vendor/$name" < "$change"; fi
	done
	echo "vendor/$name  $commit"
done
