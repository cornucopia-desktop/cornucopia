#!/bin/sh
# Builds all of cornucopia or one piece, each into its folder's build/, or starts the release workflow.
# Builds run in the build container (docker/), never on the host. Run download-deps.sh first.
set -eu
cd "$(dirname "$0")"

usage() {
	cat <<EOF
usage: $(basename "$0") [oranger|currant|figer|pearuser]
       $(basename "$0") --public --version X.Y.Z [--notes "text"] [--prerelease]
       $(basename "$0") --act --version X.Y.Z

  (no flag)        every piece into its folder's build/
  <piece>          that piece and only the libs it links
  --public         trigger release.yml through the gh CLI; it builds the pushed commit
  --act            run release.yml here through act, on a copy of the working tree; it publishes nothing
  --version <tag>  the release tag
  --notes <text>   release notes
  --prerelease     mark the release as a pre-release
EOF
}

piece=all
public=0
act=0
version=""
notes=""
prerelease=false
while [ $# -gt 0 ]; do
	case "$1" in
		--public)     public=1; shift ;;
		--act)        act=1; shift ;;
		--version)    version="${2:-}"; shift 2 ;;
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

sc2_app="sc2 libforms libsc2fields libicons libshapes libsc2ui"
oranger_steps="sc2 wlroots libforms libbase16 libshapes libicons bake oranger"
currant_steps="$sc2_app currant"
figer_steps="$sc2_app libterminal figer"
pearuser_steps="$sc2_app libterminal libpearline bake pearuser"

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

# (hole de-version :tags (build pre-release) :sev gap :needs (piece-versions pearuser-version)) --version takes any tag; it should be composed as NN-fNN.pNN.oNN.cNN.dNN: the DE's own two digits (session/, configs, install.sh, the pins), then figer, pearuser, oranger, currant and the ISO.
if [ -z "$version" ]; then
	echo "error: --public and --act need --version <tag>" >&2
	exit 1
fi

# A copy of the files git tracks or would track, as the workflow's container writes root-owned
# files into the tree it is given. --bind keeps the copy's host path, which the workflow's
# docker -v hands the host daemon.
if [ "$act" = 1 ]; then
	act_program=$(mise which act)  # mise.toml's pin, found before the copy, which mise does not trust
	copy=$(mktemp -d -t cornucopia-act.XXXXXX)
	git ls-files -z --cached --others --exclude-standard |
		tar --null --ignore-failed-read -T - -cf - | tar -xf - -C "$copy"
	git init -q "$copy"  # actions/checkout under act takes the local tree, but only from a repository
	cd "$copy"
	"$act_program" workflow_dispatch -W ".github/workflows/$workflow" --bind \
		-P ubuntu-latest=catthehacker/ubuntu:act-latest \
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
