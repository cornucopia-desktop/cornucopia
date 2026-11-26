#!/usr/bin/env bash
# Fetches figer's third-party deps into vendor/ and builds what needs building. Run once before
# ./build.sh, and again after a rev bump.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VENDOR="$ROOT/vendor"

# fetch NAME URL REV: clone into vendor/NAME, check out REV, then apply patches/NAME/*.patch.
fetch() {
    local name="$1" url="$2" rev="$3"
    local source="$VENDOR/$name"
    if [ ! -d "$source/.git" ]; then
        rm -rf "$source"
        git clone -q "$url" "$source"
    fi
    if [ "$(git -C "$source" rev-parse HEAD)" != "$rev" ]; then
        git -C "$source" fetch -q origin
        git -C "$source" checkout -q -f --detach "$rev"
    fi
    echo "  at $(git -C "$source" log --oneline -1)"
    for patch in "$ROOT/patches/$name"/*.patch; do
        [ -e "$patch" ] || continue
        if git -C "$source" apply --reverse --check "$patch" 2>/dev/null; then
            echo "  patched: $(basename "$patch")"
        else
            git -C "$source" apply "$patch"
            echo "  applied: $(basename "$patch")"
        fi
    done
}

echo "==> ghostty (libghostty-vt, the terminal; pinned 2026-11-26, needs zig 0.17)"
fetch ghostty "https://github.com/ghostty-org/ghostty.git" \
    "4ebafeb70b3dde9de578040f90fa9d8c13dfa2d0"
(cd "$VENDOR/ghostty" && zig build -Demit-lib-vt -Doptimize=ReleaseFast)
echo "  built: vendor/ghostty/zig-out/lib/libghostty-vt.a"
