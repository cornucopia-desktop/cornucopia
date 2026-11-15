#!/usr/bin/env python3
"""oranger's wire, as its readers rely on it. Usage: test.py oranger/build/oranger. Needs foot."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

wm = headless.Oranger(sys.argv[1])
try:
    kinds = [line[0] for line in wm.greeting]
    check(wm.greeting[:1] == [["version", "1", "oranger", "proto=1"]], "a connection starts with the version line")
    check(kinds[-1:] == ["sync"] and kinds.count("sync") == 1, "the dump ends with one sync")
    check({"display", "mon", "ws", "seat", "bind"} <= set(kinds), "the dump holds display, mon, ws, seat and bind")

    first, second = wm.window("first"), wm.window("second")
    check(first and second, "a mapped window arrives as a win fact after sync")

    references = []
    for _ in range(5):
        wm.counter += 1
        references.append(f"t{wm.counter}")
        wm.reader.sendall(f"WM_LINE\tref=t{wm.counter}\tstep=:where #\n".encode())
    answers = [line for line in wm.lines() if line[0] in ("wm_done", "error")]
    echoed = [field[4:] for line in answers for field in line if field.startswith("ref=")]
    check(echoed == references, "every WM_LINE gets exactly one answer, in order")

    answer, stream = wm.step(":focus #+1")
    before = stream[:stream.index(answer)] if answer in stream else []
    check(any(line[0] == "focus" for line in before), "a step's changed facts arrive before its wm_done")

    wm.windows[0].terminate()
    wm.windows[0].wait()
    check(["drop", "win", first] in wm.lines(), "a closed window's win is dropped")
    check(not any(line[:2] == ["win", first] for line in wm.lines(wm.connect())),
          "a later reader's dump has no closed window")
finally:
    wm.close()

sys.exit(1 if headless.failures else 0)
