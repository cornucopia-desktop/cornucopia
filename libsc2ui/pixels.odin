package ui

// Images drawn by the lib at one image pixel per screen pixel, using sc2's cell_width and
// cell_height. Each takes one node, under the cell node.
// (hole ui-images :tags ui :sev blocker) no image nodes; cells are the only layer.
// (hole ui-glyph-image :tags ui :sev gap) no freetype; nothing renders a glyph to pixels.
// (hole ui-box :tags ui :sev gap :needs (ui-images)) no box: a fill and a border behind cells.
// (hole ui-button :tags ui :sev gap :needs (ui-images ui-glyph-image)) no square gradient button.
