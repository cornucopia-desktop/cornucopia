#!/bin/sh
# Builds all of fig, each piece into its folder's build/. Runs in the build container, never on the host.
# (hole release-tarball :tags build) makes no release; like kippsrv's, a fig-VERSION-linux-x86_64.tar.gz of the installed tree and install.sh, on GitHub.
# (hole xbps-package :tags build :needs (deps-list)) makes no xbps package; xbps-create from install.sh's DESTDIR, xbps-rindex into a repo on the VPS that fig system takes.
set -eu
cd "$(dirname "$0")"

# libsc2ui takes FreeType's objects from sc2's build.
vendor/sc2/build.sh release
[ -d vendor/wlroots/build ] || meson setup vendor/wlroots/build vendor/wlroots --buildtype=release \
	-Ddefault_library=static -Dexamples=false -Dxwayland=enabled -Dxcb-errors=disabled
ninja -C vendor/wlroots/build
for library in libsc2ui libsc2fields libforms libbase16 libicons libshapes; do
	"$library/build.sh"
done
oranger/build.sh
mkdir -p figbar/build
odin build figbar -out:figbar/build/figbar -o:speed -vet -strict-style
formjecter/build.sh
