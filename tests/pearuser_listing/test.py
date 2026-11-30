#!/usr/bin/env python3
"""pearuser's listing selection: pearuser.listing.select selects paths in a listing read again since
it was last drawn, as after a run off the frame, and refuses a path from another folder. A folder
read lists folders first, by name with case ignored; a symlink is a folder when its target is; a
pipe or a symlink to one is listed without being opened; an unreadable folder is a problem. Usage: test.py. Needs odin, cargo,
and ../build.sh run once for the libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_listing/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

folder = scratch + "/folder"
os.makedirs(folder)
for name in ("a", "b", "c"):
    open(f"{folder}/{name}", "w").close()


def run(*words):
    """The helper's exit code and lines."""
    done = subprocess.run([helper, *words], capture_output=True, text=True)
    return done.returncode, done.stdout.splitlines()


check(run("select", folder, folder + "/a", folder + "/c") == (0, ["ok", folder + "/a", folder + "/c"]),
      "paths are selected in a listing read again and not yet drawn")
check(run("select", folder, scratch + "/elsewhere") == (0, ["problem " + scratch + "/elsewhere"]),
      "a path outside the shown folder is refused")

mixed = scratch + "/mixed"
os.makedirs(mixed + "/Zeta")
os.makedirs(mixed + "/alpha")
for name in ("b.txt", "A.txt", "émile", "Émile2", "ab", "a"):
    open(f"{mixed}/{name}", "w").close()
os.symlink(mixed + "/alpha", mixed + "/link to folder")
os.symlink(mixed + "/nowhere", mixed + "/broken link")
os.mkfifo(mixed + "/pipe")
os.symlink(mixed + "/pipe", mixed + "/link to pipe")
try:
    entries = subprocess.run([helper, "entries", mixed], capture_output=True, text=True, timeout=10).stdout.splitlines()
except subprocess.TimeoutExpired:
    entries = None
check(entries is not None, "a pipe and a symlink to one are listed without being opened")
check(entries == ["folder alpha", "folder link to folder", "folder Zeta",
                  "file a", "file A.txt", "file ab", "file b.txt", "file broken link", "file link to pipe",
                  "file pipe", "file émile", "file Émile2"],
      "folders first, then names with case ignored; a symlink to a folder is one, a broken one a file")

locked = scratch + "/locked"
os.makedirs(locked)
os.chmod(locked, 0)
if os.access(locked, os.R_OK):
    print("skip an unreadable folder is a problem: running as root")
else:
    check(run("entries", locked)[1][0].startswith("problem"), "an unreadable folder is a problem")
os.chmod(locked, 0o700)

sys.exit(1 if headless.failures else 0)
