# Sets every glyph's advance to sc2's cell, 625 units (12px at 19.2px), and centers the glyph in it,
# as vendor/sc2/host/font.c places glyphs.
import sys

from fontTools.ttLib import TTFont

CELL = 625

source, target = sys.argv[1], sys.argv[2]
font = TTFont(source)
glyf, hmtx = font["glyf"], font["hmtx"]
for name in font.getGlyphOrder():
    advance, bearing = hmtx[name]
    shift = (CELL - advance) // 2
    glyph = glyf[name]
    if glyph.numberOfContours > 0:
        glyph.coordinates.translate((shift, 0))
    glyph.recalcBounds(glyf)
    hmtx[name] = (CELL if advance else 0, bearing + shift)
font["hhea"].advanceWidthMax = CELL
font["OS/2"].xAvgCharWidth = CELL
font.flavor = "woff2"
font.save(target)
