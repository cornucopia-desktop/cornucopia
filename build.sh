#!/bin/sh
# Builds all of cornucopia or one piece, each into its folder's build/. Run download-deps.sh first.
# This links against the host's glibc. Releases are built in the Void container (docker/) by release.yml.
set -eu
cd "$(dirname "$0")"
. ./steps.sh

usage() {
	echo "usage: $(basename "$0") [oranger|console|currant|figer|pearuser|pome]"
}

case "${1:-all}" in
	oranger)  steps=$oranger_steps ;;
	console)  steps=$console_steps ;;
	currant)  steps=$currant_steps ;;
	figer)    steps=$figer_steps ;;
	pearuser) steps=$pearuser_steps ;;
	pome)     steps=$pome_steps ;;
	all)      steps="formjecter $oranger_steps $console_steps $currant_steps $figer_steps $pome_steps" ;;
	-h|--help) usage; exit 0 ;;
	*) echo "unknown argument: $1" >&2; usage; exit 1 ;;
esac

# step NAME: build NAME once, however many pieces take it.
built=""
step() {
	case " $built " in *" $1 "*) return ;; esac
	built="$built $1"
	case "$1" in
		sc2) vendor/sc2/build.sh release ;;  # libsc2.a, and the FreeType objects libsc2ui and oranger take
		wlroots)
			[ -d vendor/wlroots/build ] || meson setup vendor/wlroots/build vendor/wlroots --buildtype=release -Dwerror=false \
				-Ddefault_library=static -Dexamples=false -Dxwayland=enabled -Dxcb-errors=disabled \
				-Dbackends=drm,libinput,x11 -Drenderers=gles2,vulkan -Dallocators=gbm,udmabuf
			ninja -C vendor/wlroots/build ;;
		libforms | formjecter) "vendor/forms/$1/build.sh" ;;
		bake) tools/bake/build.sh ;;  # each standalone's config, cornucopia's froms resolved
		lib*) "libs/$1/build.sh" ;;
		*) "$1/build.sh" ;;
	esac
}

for name in $steps; do
	step "$name"
done
