#!/bin/sh
# Builds build/pearuser. Run ../build.sh once first, for sc2 and the libs.
set -eu
cd "$(dirname "$0")"
mkdir -p build
../tools/bake/build/bake .. src/pearuser.conf build/pearuser.conf  # src/pearuser.conf, cornucopia's froms resolved
cargo build -q --release --manifest-path rust-util-deps/Cargo.toml  # hatchzip and fff, one staticlib
cargo about -L error generate -c rust-util-deps/about.toml --manifest-path rust-util-deps/Cargo.toml \
	rust-util-deps/about.hbs -o build/crate-notices.txt  # the crates' licenses, for NOTICES
../tools/notices.sh build/NOTICES pearuser freetype go-mono microui stb bcdec ghostty lua helix hatchzip fff flea crates
odin build src -define:VERSION="$(cat VERSION)" -define:RASTER_MODELS_FROM_APP=true -out:build/pearuser -o:speed -vet -strict-style -collection:libs=../libs
