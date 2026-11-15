-- tabs: the focused window fills the area and the others wait hidden behind it,
-- in the # order, so :focus #+1 is the next tab. Pick it with :layout tabs.
oranger.layout("tabs", function(ctx)
  local area, gaps = ctx.area, ctx.gaps
  local shown = ctx.focused or ctx.windows[1].id
  local placed = {}
  for _, window in ipairs(ctx.windows) do
    if window.id == shown then
      placed[#placed + 1] = { id = window.id, x = area.x + gaps, y = area.y + gaps,
                              width = math.max(1, area.width - 2 * gaps),
                              height = math.max(1, area.height - 2 * gaps) }
    else
      placed[#placed + 1] = { id = window.id, hide = true }
    end
  end
  return placed
end)
