#!/bin/sh
# Builds target/release/libraster_models.a, polysmelt behind libraster's model.c, and
# ../build/crate-notices.txt, its crates' licenses for NOTICES.
set -eu
cd "$(dirname "$0")"
mkdir -p ../build
cargo build -q --release
cargo about -L error generate -c about.toml about.hbs -o ../build/crate-notices.txt
