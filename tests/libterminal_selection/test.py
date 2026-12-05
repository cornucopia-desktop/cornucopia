#!/usr/bin/env python3
"""libterminal's mouse selection: a drag holds both end cells either way, across rows too; a double
and triple click take the word and the line; a click lets go of it; a cell beyond the view selects
nothing; the view marks what is selected. Usage: test.py. Needs odin, and ../build.sh run once for
the libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libterminal_selection/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

shell = scratch + "/shell"
with open(shell, "w") as script:
    script.write("#!/bin/sh\nprintf 'hello world\\r\\nsecond line\\r\\nready'\nsleep 20\n")
os.chmod(shell, 0o755)
lines = subprocess.run([helper], capture_output=True, text=True, timeout=20, env=dict(os.environ, SHELL=shell)).stdout.splitlines()
said = dict(line.split(": ", 1) for line in lines)

check(said.get("drag right") == '"hello"', "a drag right holds the cell pressed and the cell let go")
check(said.get("drag left") == '"world"', "a drag left holds both end cells too")
check(said.get("drag across rows") == '"llo world\\nseco"', "a drag across rows runs as the text does")
check(said.get("drag beyond the view") == "none", "a drag to a row beyond the view selects nothing")
check(said.get("double click") == '"line"', "a double click selects the word")
check(said.get("triple click") == '"second line"', "a triple click selects the line")
check(said.get("click after a selection") == "none", "a click lets go of the selection")
check(said.get("click beyond the view") == "none", "a click beyond the view selects nothing")
check(said.get("selected cells") == "11111000", "the view marks the selected cells")

sys.exit(1 if headless.failures else 0)
