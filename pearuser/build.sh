#!/bin/sh
# Builds build/pearuser. Run ../build.sh once first, for sc2 and the libs.
set -eu
cd "$(dirname "$0")"
mkdir -p build
../tools/bake/build/bake .. src/pearuser.conf build/pearuser.conf  # src/pearuser.conf, cornucopia's froms resolved
cargo build -q --release --manifest-path rust-util-deps/Cargo.toml  # hatchzip and fff, one staticlib
odin build src -define:VERSION="$(cat VERSION)" -out:build/pearuser -o:speed -vet -strict-style -collection:libs=../libs
