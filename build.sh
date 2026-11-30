#!/bin/sh
# (hole cornucopia-rename :tags (build pre-release) :sev gap) the desktop is named fig everywhere (this repo, ~/.config/fig, /usr/share/fig, fig-session, figer, figshell, figlibs, the ISO, every from path); all of it becomes cornucopia, ws.md decision 30.
# Builds all of fig, each piece into its folder's build/, or starts the release workflow.
# Builds run in the build container (docker/), never on the host. Run download-deps.sh first.
set -eu
cd "$(dirname "$0")"

usage() {
	cat <<EOF
usage: $(basename "$0")
       $(basename "$0") --public --version X.Y.Z [--notes "text"] [--prerelease]

  (no flag)        every piece into its folder's build/
  --public         trigger release.yml through the gh CLI; it builds the pushed commit
  --version <tag>  the release tag
  --notes <text>   release notes
  --prerelease     mark the release as a pre-release
EOF
}

public=0
version=""
notes=""
prerelease=false
while [ $# -gt 0 ]; do
	case "$1" in
		--public)     public=1; shift ;;
		--version)    version="${2:-}"; shift 2 ;;
		--notes)      notes="${2:-}"; shift 2 ;;
		--prerelease) prerelease=true; shift ;;
		-h|--help)    usage; exit 0 ;;
		*) echo "unknown flag: $1" >&2; usage; exit 1 ;;
	esac
done

if [ "$public" = 0 ]; then
	# libsc2ui takes FreeType's objects from sc2's build.
	vendor/sc2/build.sh release
	[ -d vendor/wlroots/build ] || meson setup vendor/wlroots/build vendor/wlroots --buildtype=release \
		-Ddefault_library=static -Dexamples=false -Dxwayland=enabled -Dxcb-errors=disabled \
		-Dbackends=drm,libinput,x11 -Drenderers=gles2,vulkan -Dallocators=gbm,udmabuf
	ninja -C vendor/wlroots/build
	vendor/forms/libforms/build.sh
	vendor/forms/formjecter/build.sh
	for library in libsc2ui libsc2fields libbase16 libicons libshapes libterminal libpearline; do
		"figlibs/$library/build.sh"
	done
	oranger/build.sh
	figshell/build.sh
	figer/build.sh
	pearuser/build.sh
	exit 0
fi

# It builds nothing here. The workflow builds from the commit GitHub has, so
# a release never carries a local change that was never pushed.
workflow=release.yml

if [ -z "$version" ]; then
	echo "error: --public needs --version <tag>" >&2
	exit 1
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
