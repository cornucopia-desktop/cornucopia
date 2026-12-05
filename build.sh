#!/bin/sh
# Builds all of cornucopia or one piece, each into its folder's build/, or starts the release workflow.
# Builds run in the build container (docker/), never on the host. Run download-deps.sh first.
set -eu
cd "$(dirname "$0")"

usage() {
	cat <<EOF
usage: $(basename "$0") [oranger|currant|figer|pearuser]
       $(basename "$0") --public [--notes "text"] [--prerelease]
       $(basename "$0") --act
       $(basename "$0") --bump

  (no flag)        every piece into its folder's build/
  <piece>          that piece and only the libs it links
  --public         trigger release.yml through the gh CLI; it builds the pushed commit
  --act            run release.yml here through act, on a copy of the working tree; it publishes nothing
  --notes <text>   release notes
  --prerelease     mark the release as a pre-release
  --bump           raise the VERSION of each part changed since the last release, once

The release tag is made of the VERSION files: the DE's own two digits (session/, the configs,
install.sh, the pins), then figer, pearuser, oranger, currant and the ISO, as 01-f01.p01.o01.c01.d01.
A part's version goes up once a release, when its files changed: its folder, and the libs and tools
its build steps take. --public refuses while a changed part still holds its released version.
EOF
}

piece=all
public=0
act=0
bump=0
notes=""
prerelease=false
while [ $# -gt 0 ]; do
	case "$1" in
		--public)     public=1; shift ;;
		--act)        act=1; shift ;;
		--bump)       bump=1; shift ;;
		--notes)      notes="${2:-}"; shift 2 ;;
		--prerelease) prerelease=true; shift ;;
		-h|--help)    usage; exit 0 ;;
		oranger|currant|figer|pearuser) piece="$1"; shift ;;
		*) echo "unknown argument: $1" >&2; usage; exit 1 ;;
	esac
done

# step NAME: build NAME once, however many pieces take it.
built=""
step() {
	case " $built " in *" $1 "*) return ;; esac
	built="$built $1"
	case "$1" in
		sc2) vendor/sc2/build.sh release ;;  # libsc2.a, and the FreeType objects libsc2ui and oranger take
		wlroots)
			[ -d vendor/wlroots/build ] || meson setup vendor/wlroots/build vendor/wlroots --buildtype=release \
				-Ddefault_library=static -Dexamples=false -Dxwayland=enabled -Dxcb-errors=disabled \
				-Dbackends=drm,libinput,x11 -Drenderers=gles2,vulkan -Dallocators=gbm,udmabuf
			ninja -C vendor/wlroots/build ;;
		libforms | formjecter) "vendor/forms/$1/build.sh" ;;
		bake) tools/bake/build.sh ;;  # each standalone's config, cornucopia's froms resolved
		lib*) "libs/$1/build.sh" ;;
		*) "$1/build.sh" ;;
	esac
}

sc2_app="sc2 libforms libsc2fields libraster libraster/models libshapes libsc2ui libpiece"
oranger_steps="sc2 wlroots libforms libbase16 libshapes libraster libpiece bake oranger"
currant_steps="$sc2_app currant"
figer_steps="$sc2_app libterminal figer"
pearuser_steps="$sc2_app libterminal libpearline bake pearuser"

# part_paths PART: the files PART is built from. The pins and configs are the DE's own.
part_paths() {
	case "$1" in
		.) echo "session global.conf actions.conf install.sh download-deps.sh patches" ;;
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
		echo "error: changed since $released_tag with its version still held:$stale; run ./build.sh --bump" >&2
		exit 1
	fi
}

if [ "$bump" = 1 ]; then
	versions_walk bump
	exit 0
fi

if [ "$public" = 0 ] && [ "$act" = 0 ]; then
	case "$piece" in
		oranger)  steps=$oranger_steps ;;
		currant)  steps=$currant_steps ;;
		figer)    steps=$figer_steps ;;
		pearuser) steps=$pearuser_steps ;;
		all)      steps="formjecter $oranger_steps $currant_steps $figer_steps $pearuser_steps" ;;
	esac
	for name in $steps; do
		step "$name"
	done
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

# A copy of the files git tracks or would track, as the workflow's container writes root-owned
# files into the tree it is given. --bind keeps the copy's host path, which the workflow's
# docker -v hands the host daemon. One copy, on disk: a build is gigabytes, and /tmp may be RAM. The
# last run's copy goes first, through act's own image, as its files are root's.
if [ "$act" = 1 ]; then
	act_program=$(mise which act)  # mise.toml's pin, found before the copy, which mise does not trust
	act_image=catthehacker/ubuntu:act-latest
	copy="${XDG_CACHE_HOME:-$HOME/.cache}/cornucopia/act"
	if [ -d "$copy" ]; then
		docker run --rm -v "$copy:/copy" "$act_image" sh -c 'rm -rf /copy/* /copy/.[!.]*'
	fi
	mkdir -p "$copy"
	git ls-files -z --cached --others --exclude-standard |
		tar --null --ignore-failed-read -T - -cf - | tar -xf - -C "$copy"
	git init -q "$copy"  # actions/checkout under act takes the local tree, but only from a repository
	cd "$copy"
	"$act_program" workflow_dispatch -W ".github/workflows/$workflow" --bind \
		-P ubuntu-latest="$act_image" \
		--input version="$version" --input notes="" --input prerelease=false
	printf '==> release assets in %s\n' "$copy"
	exit 0
fi

if ! command -v gh >/dev/null 2>&1; then
	echo "error: no gh CLI. Install it and run 'gh auth login'" >&2
	exit 1
fi

repo=$(gh repo view --json nameWithOwner -q '.nameWithOwner' 2>/dev/null || true)
if [ -z "$repo" ]; then
	echo "error: not a GitHub repository, or gh is not authenticated" >&2
	exit 1
fi

if gh release view "$version" >/dev/null 2>&1; then
	echo "error: $version is released already; run ./build.sh --bump" >&2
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
