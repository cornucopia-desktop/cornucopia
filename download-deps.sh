#!/bin/sh
# Fills vendor/ from each repo at its pinned commit. A change to vendored code
# is made and pushed in its own repo, then its pin moves here.
set -eu
cd "$(dirname "$0")"

# vendor/<name>  repo  commit  path in the repo
pins='
sc2      https://github.com/ItsNotPaths/sc2      70da943ef42694652607f79dd088c846c2638c2f
kippsrv  https://github.com/ItsNotPaths/kippsrv  dccf0d702d317c99c9de5b6a4de44d384d9c3eb8
cl       https://github.com/ItsNotPaths/oket     74710a880f0b9f944625a1120173672187b28b2c  src/cl
uni      https://github.com/ItsNotPaths/oket     74710a880f0b9f944625a1120173672187b28b2c  src/uni
kipp     https://github.com/ItsNotPaths/kipp     b636b21b3779e036c8da20335e93b7cc9f885d7f
'

clones=$(mktemp -d)
trap 'rm -rf "$clones"' EXIT

echo "$pins" | while read -r name repo commit path; do
	[ -n "$name" ] || continue
	git clone -q --bare "$repo" "$clones/$name"
	git -C "$clones/$name" archive -o "$clones/$name.tar" "$commit:${path:-}"
	rm -rf "vendor/$name"
	mkdir -p "vendor/$name"
	tar -x -f "$clones/$name.tar" -C "vendor/$name"
	echo "vendor/$name  $commit"
done
