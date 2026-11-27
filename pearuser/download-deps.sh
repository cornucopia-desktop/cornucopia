#!/usr/bin/env bash
# Fetches pearuser's third-party deps into vendor/. Run once before ./build.sh, and again after a
# rev bump.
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

echo "==> tree-sitter (the runtime, linked in; v0.27.2)"
fetch tree-sitter "https://github.com/tree-sitter/tree-sitter.git" \
    "3fb7be49145acfb07e33b61ed5689e2b6771b2e9"

echo "==> tree-sitter-bash (the one grammar in the binary; v0.25.1)"
fetch tree-sitter-bash "https://github.com/tree-sitter/tree-sitter-bash.git" \
    "a06c2e4415e9bc0346c6b86d401879ffb44058f7"

echo "==> hatchzip (archives as folders, under hz; oter's pin)"
fetch hatchzip "https://github.com/xevrion/hatchzip.git" \
    "50fa69c1e8b73f53d7b0cc592c303c66fd7ad8c5"

echo "==> fff (fuzzy find and grep, crates/fff-c; v0.11.0)"
fetch fff "https://github.com/dmtrKovalenko/fff.nvim.git" \
    "95fd777c2529fc7b4d7572dabff64cc07268f2c5"
