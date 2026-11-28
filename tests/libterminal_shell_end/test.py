#!/usr/bin/env python3
"""libterminal after its shell exits: it says so, and still gives the folder the shell was last in,
which pearuser opens a listing of. Usage: test.py. Needs odin, and ../build.sh run once for the
libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libterminal_shell_end/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)

folder = scratch + "/last folder"
os.makedirs(folder)
lines = subprocess.run([helper, folder], capture_output=True, text=True, timeout=20,
                       env=dict(os.environ, SHELL="/bin/sh")).stdout.splitlines()
check(lines[:1] == ["ended"], "a shell that exits is said to have ended")
check(lines[1:] == [folder], "the folder it was last in is still given once it has ended")

sys.exit(1 if headless.failures else 0)
