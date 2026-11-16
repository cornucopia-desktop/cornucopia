#!/usr/bin/env python3
"""@ and # addresses, as plumer relies on them. Usage: test.py oranger/build/oranger. Needs foot."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check


def app(answer):
    return next((field[4:] for field in answer or [] if field.startswith("app=")), None)


LAYOUTS = """
oranger.layout("byname", function(ctx)
  local windows = {}
  for _, window in ipairs(ctx.windows) do windows[#windows + 1] = window end
  table.sort(windows, function(left, right) return left.app < right.app end)
  local placed = {}
  for _, window in ipairs(windows) do
    placed[#placed + 1] = { id = window.id, x = ctx.area.x, y = ctx.area.y, width = 100, height = 100 }
  end
  return placed
end)
oranger.slot("left", { app = "side" })
oranger.layout("broken", function(ctx) return { { id = ctx.windows[1].id, x = -5, y = 0, width = 1, height = 1 } } end)
"""

wm = headless.Oranger(sys.argv[1], config=LAYOUTS)
try:
    for name in ("a", "b", "c"):
        wm.window(name)
    wm.step(":layout byname")
    check([app(wm.step(f":where #{position}")[0]) for position in (1, 2, 3)] == ["a", "b", "c"],
          "a Lua layout's returned order is the # order")
    answer, _ = wm.step(":layout broken")
    check(answer and answer[0] == "wm_done" and app(wm.step(":where #1")[0]) == "a",
          "a broken layout falls back to tile and keeps the order")
    wm.step(":layout tile")
    order = [app(wm.step(f":where #{position}")[0]) for position in (1, 2, 3)]
    check(sorted(order) == ["a", "b", "c"], "#1 to #3 name the three windows")

    side = wm.window("side")
    check(app(wm.step(":where @left")[0]) == "side", "@left names the window its app claimed")
    wm.step(":focus #1")
    answer, stream = wm.step(":show left")
    check(["slot", "left", "shown=1", f"win={side}"] in stream, "showing a slot publishes it")
    check(app(wm.step(":where #")[0]) == order[0], "with a slot focused, # is the window you came from")
    check("side" not in [app(wm.step(f":where #{position}")[0]) for position in (1, 2, 3, 4)],
          "a slot window is not in the # order")
    wm.step(":toggle left")

    wm.step(":focus #1")
    check(app(wm.step(":where #+1")[0]) == order[1], ":where #+1 follows the # order")
    check(app(wm.step(":where #-1")[0]) == order[2], "#-1 from the first wraps to the last")
    check(app(wm.step(":where #9")[0]) == order[2], "a position past the end reads as the last window")

    wm.step(":move #3 #1")
    check([app(wm.step(f":where #{position}")[0]) for position in (1, 2, 3)] == [order[2], order[0], order[1]],
          "a moved window is inserted and the rest move down one")

    wm.step(":move #1 @2")
    wm.step(":move #1 @2#9")
    check(app(wm.step(":where @2#1")[0]) == order[2], "a window moved to an empty workspace is #1")
    check(app(wm.step(":where @+1#2")[0]) == order[0], "@+1#2 finds window 2 on the next workspace, put last by #9")

    answer, _ = wm.step(":focus @5")
    check(answer and answer[0] == "wm_done", ":focus on an empty workspace still switches")
    answer, _ = wm.step(":where #")
    check(answer and answer[:2] == ["error", "badarg"], "an empty workspace has no window to name")

    wm.step(":move @2#* #1")
    check([app(wm.step(f":where #{position}")[0]) for position in (1, 2)] == [order[2], order[0]],
          "#* moves every window on a workspace, in # order")
    answer, _ = wm.step(":where #*")
    check(answer and answer[:2] == ["error", "badarg"], ":where names one window, so #* is refused")
finally:
    wm.close()

sys.exit(1 if headless.failures else 0)
