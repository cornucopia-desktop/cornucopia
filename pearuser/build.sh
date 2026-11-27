#!/bin/sh
# Builds build/pearuser. Run ../build.sh once first, for sc2 and the libs.
set -eu
cd "$(dirname "$0")"
mkdir -p build
odin build src -out:build/pearuser -o:speed -vet -strict-style
