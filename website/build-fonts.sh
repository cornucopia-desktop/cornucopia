#!/usr/bin/env bash
# fonts/: vendor/fonts' Iosevka Term cut to Latin, on sc2's cell. Needs uv, and ../download-deps.sh run once.
set -euo pipefail

website=$(cd "$(dirname "$0")" && pwd)
vendor_fonts=$website/../vendor/fonts
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

latin="U+0020-007E,U+00A0-00FF,U+2014,U+2018-201D,U+2022,U+2026,U+2190-2193,U+2500-257F,U+25B2-25BC"
fonttools=(uvx --quiet --from fonttools --with brotli)

for weight in Regular Bold; do
    "${fonttools[@]}" pyftsubset "$vendor_fonts/IosevkaTermNerdFontMono-$weight.ttf" \
        --unicodes="$latin" --layout-features='' --flavor=woff2 --output-file="$work/subset.woff2"
    "${fonttools[@]}" python -I "$website/cellfont.py" "$work/subset.woff2" "$work/cell.woff2"
    mv "$work/cell.woff2" "$website/fonts/iosevka-cell-${weight,,}.woff2"
done
cp "$vendor_fonts/LICENSE.md" "$website/fonts/LICENSE.md"
