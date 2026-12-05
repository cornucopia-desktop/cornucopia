#!/bin/sh
# Builds src/bar/ as build/currant. Run ../build.sh once first, for sc2 and the libs.
set -eu
cd "$(dirname "$0")"
mkdir -p build
../tools/notices.sh build/NOTICES currant freetype go-mono microui stb bcdec flea raster-crates
odin build src/bar -define:VERSION="$(cat VERSION)" -out:build/currant -o:speed -vet -strict-style -collection:libs=../libs
