#!/bin/sh
# Builds build/pome. Run ../build.sh pome once first, for sc2, the libs and pearuser's rust-util-deps.
set -eu
cd "$(dirname "$0")"
mkdir -p build
../tools/notices.sh build/NOTICES pome freetype go-mono microui stb bcdec flea helix hatchzip fff crates
# (hole pome-rust-lib :tags (pome build) :sev polish) pome links pearuser's rust-util-deps whole, hatchzip and its crates too; helix and fff should be a staticlib of their own.
odin build src -define:VERSION="$(cat VERSION)" -define:RASTER_MODELS_FROM_APP=true -out:build/pome -o:speed -vet -strict-style \
	-collection:libs=../libs -collection:pear=../pearuser/src
