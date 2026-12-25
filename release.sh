#!/bin/sh
# Starts release.yml on GitHub, which builds the pushed commit in the Void container and publishes it.
set -eu
cd "$(dirname "$0")"
. ./steps.sh

usage() {
	cat <<EOF
usage: $(basename "$0") [--notes "text"] [--prerelease]
       $(basename "$0") --bump

  (no flag)        trigger release.yml through the gh CLI; it builds the pushed commit
  --notes <text>   release notes
  --prerelease     mark the release as a pre-release
  --bump           raise the VERSION of each part changed since the last release, once

The release tag is made of the VERSION files: the DE's own two digits (session/, console/, pome/, the
configs, install.sh, the pins), then figer, pearuser, oranger, currant and the ISO, as 01-f01.p01.o01.c01.d01.
A part's version goes up once a release, when its files changed: its folder, and the libs and tools
its build steps take. A release refuses while a changed part still holds its released version.
EOF
}

bump=0
notes=""
prerelease=false
while [ $# -gt 0 ]; do
	case "$1" in
		--bump)       bump=1; shift ;;
		--notes)      notes="${2:-}"; shift 2 ;;
		--prerelease) prerelease=true; shift ;;
		-h|--help)    usage; exit 0 ;;
		*) echo "unknown argument: $1" >&2; usage; exit 1 ;;
	esac
done

if ! command -v gh >/dev/null 2>&1; then
	echo "error: no gh CLI. Install it and run 'gh auth login'" >&2
	exit 1
fi

# part_paths PART: the files PART is built from. The pins, the configs, console and pome are the DE's own.
part_paths() {
	case "$1" in
		.) echo "session console pome global.conf actions.conf install.sh download-deps.sh patches assets" ;;
		iso) echo iso ;;
		*)
			eval "part_steps=\$${1}_steps"
			for name in $part_steps; do
				case "$name" in
					sc2 | wlroots | libforms | formjecter) ;;  # pinned: the DE's
					bake) echo tools/bake ;;
					lib*) echo "libs/$name" ;;
					*) echo "$name" ;;
				esac
			done ;;
	esac
}

# released_digits PART: PART's two digits in released_tag.
released_digits() {
	case "$1" in
		.) echo "${released_tag%%-*}"; return ;;
		figer) letter=f ;;
		pearuser) letter=p ;;
		oranger) letter=o ;;
		currant) letter=c ;;
		iso) letter=d ;;
	esac
	echo "$released_tag" | sed -n "s/.*[-.]$letter\([0-9][0-9]\).*/\1/p"
}

# versions_walk bump|check: each part changed since the last release, against its released
# version. bump raises it by one, from the working tree; check refuses a pushed HEAD that holds it.
versions_walk() {
	released_tag=$(gh release list --limit 1 --exclude-drafts --json tagName -q '.[0].tagName')
	if [ -z "$released_tag" ]; then
		echo "==> nothing released yet; each part ships at its VERSION"
		return 0
	fi
	released_commit=$(git ls-remote origin "refs/tags/$released_tag" "refs/tags/$released_tag^{}" | tail -n 1 | cut -f 1)
	if ! git cat-file -e "$released_commit^{commit}" 2>/dev/null; then
		echo "error: $released_tag's commit is not here; git fetch first" >&2
		exit 1
	fi
	stale=""
	for part in . figer pearuser oranger currant iso; do
		# shellcheck disable=SC2046 # one path a word
		if [ "$1" = bump ]; then
			git diff --quiet "$released_commit" -- $(part_paths "$part") && continue
		else
			git diff --quiet "$released_commit" HEAD -- $(part_paths "$part") && continue
		fi
		released=$(released_digits "$part")
		current=$(cat "$part/VERSION")
		[ "${current#0}" -gt "${released#0}" ] && continue
		if [ "$1" = check ]; then
			stale="$stale $part"
			continue
		fi
		next=$((${released#0} + 1))
		if [ "$next" -gt 99 ]; then
			echo "error: $part/VERSION is past 99" >&2
			exit 1
		fi
		printf '%02d\n' "$next" > "$part/VERSION.new"
		mv "$part/VERSION.new" "$part/VERSION"
		printf '==> %s: %s to %02d\n' "$part" "$released" "$next"
	done
	if [ -n "$stale" ]; then
		echo "error: changed since $released_tag with its version still held:$stale; run ./release.sh --bump" >&2
		exit 1
	fi
}

if [ "$bump" = 1 ]; then
	versions_walk bump
	exit 0
fi

# It builds nothing here. The workflow builds from the commit GitHub has, so
# a release never carries a local change that was never pushed.
workflow=release.yml

for folder in . figer pearuser oranger currant iso; do
	case "$(cat "$folder/VERSION")" in
		[0-9][0-9]) ;;
		*) echo "error: $folder/VERSION must hold two digits" >&2; exit 1 ;;
	esac
done
version="$(cat VERSION)-f$(cat figer/VERSION).p$(cat pearuser/VERSION).o$(cat oranger/VERSION).c$(cat currant/VERSION).d$(cat iso/VERSION)"

repo=$(gh repo view --json nameWithOwner -q '.nameWithOwner' 2>/dev/null || true)
if [ -z "$repo" ]; then
	echo "error: not a GitHub repository, or gh is not authenticated" >&2
	exit 1
fi

if gh release view "$version" >/dev/null 2>&1; then
	echo "error: $version is released already; run ./release.sh --bump" >&2
	exit 1
fi
versions_walk check

printf '==> trigger %s on %s (%s)\n' "$workflow" "$repo" "$version"
old_id=$(gh run list --workflow="$workflow" --limit 1 \
	--json databaseId -q '.[0].databaseId' 2>/dev/null || echo "")

gh workflow run "$workflow" \
	--field version="$version" \
	--field notes="$notes" \
	--field prerelease="$prerelease"

echo "==> waiting for the run to appear"
new_id=""
attempt=0
while [ "$attempt" -lt 30 ]; do
	attempt=$((attempt + 1))
	sleep 2
	latest_id=$(gh run list --workflow="$workflow" --limit 1 \
		--json databaseId -q '.[0].databaseId' 2>/dev/null || echo "")
	if [ -n "$latest_id" ] && [ "$latest_id" != "$old_id" ]; then
		new_id="$latest_id"
		break
	fi
done

if [ -z "$new_id" ]; then
	echo "error: no new workflow run appeared" >&2
	exit 1
fi

printf '==> watching run %s\n' "$new_id"
gh run watch "$new_id" --exit-status
