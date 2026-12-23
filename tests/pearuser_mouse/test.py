#!/usr/bin/env python3
"""The mouse in pearuser's text view, outside the text's lines too. Usage: test.py. Needs odin,
cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_mouse/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

TEXT = "one\ntwo\nsix"  # drawn from x 2, right of the line numbers, and y 5


def mouse(pressed, released):
    """The selection's anchor and head after a press and a release; None after a crash."""
    done = subprocess.run([helper, TEXT, *map(str, pressed + released)], capture_output=True, text=True, timeout=10)
    return tuple(map(int, done.stdout.split())) if done.returncode == 0 else None


check(mouse((3, 6), (3, 6)) == (5, 5), "a click puts the caret under the mouse")
check(mouse((3, 8), (3, 8)) == (9, 9), "a click just below the text puts the caret on the last line")
check(mouse((3, 14), (3, 14)) == (9, 9), "a click far below the text puts the caret on the last line")
check(mouse((3, 6), (3, 12)) == (5, 9), "a drag below the text selects into the last line")
check(mouse((3, 6), (3, 1)) == (5, 1), "a drag above the text selects into the first line")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
