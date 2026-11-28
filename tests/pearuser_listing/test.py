#!/usr/bin/env python3
"""pearuser's listing selection: pearuser.listing.select selects paths in a listing read again since
it was last drawn, as after a run off the frame, and refuses a path from another folder. Usage: test.py. Needs odin, cargo,
and ../build.sh run once for the libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_listing/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)

folder = scratch + "/folder"
os.makedirs(folder)
for name in ("a", "b", "c"):
    open(f"{folder}/{name}", "w").close()


def run(*words):
    """The helper's exit code and lines."""
    done = subprocess.run([helper, *words], capture_output=True, text=True)
    return done.returncode, done.stdout.splitlines()


check(run(folder, folder + "/a", folder + "/c") == (0, ["ok", folder + "/a", folder + "/c"]),
      "paths are selected in a listing read again and not yet drawn")
check(run(folder, scratch + "/elsewhere") == (0, ["problem " + scratch + "/elsewhere"]),
      "a path outside the shown folder is refused")

sys.exit(1 if headless.failures else 0)
