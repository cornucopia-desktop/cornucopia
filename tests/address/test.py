#!/usr/bin/env python3
"""@ and # addresses, as plumer relies on them. Usage: test.py oranger/build/oranger. Needs foot."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check


def app(answer):
    return next((field[4:] for field in answer or [] if field.startswith("app=")), None)


wm = headless.Oranger(sys.argv[1])
try:
    for name in ("a", "b", "c"):
        wm.window(name)
    order = [app(wm.step(f":where #{position}")[0]) for position in (1, 2, 3)]
    check(sorted(order) == ["a", "b", "c"], "#1 to #3 name the three windows")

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
finally:
    wm.close()

sys.exit(1 if headless.failures else 0)
