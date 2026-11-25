#!/bin/sh
# Builds all of fig, each piece into its folder's build/. Runs in the build container, never on the host.
# (hole release-tarball :tags build :needs (build-floor wlroots-static)) makes no release; like kippsrv's, a fig-VERSION-linux-x86_64.tar.gz of the installed tree and install.sh, on GitHub.
# (hole xbps-package :tags build :needs (deps-list)) makes no xbps package; xbps-create from install.sh's DESTDIR, xbps-rindex into a repo on the VPS that fig system takes.
set -eu
cd "$(dirname "$0")"

# libsc2ui takes FreeType's objects from sc2's build.
vendor/sc2/build.sh release
for library in libsc2ui libsc2fields libforms libbase16 libicons libshapes; do
	"$library/build.sh"
done
make -s -C oranger
mkdir -p figbar/build
odin build figbar -out:figbar/build/figbar -o:speed -vet -strict-style
formjecter/build.sh
