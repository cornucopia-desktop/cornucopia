#!/usr/bin/env python3
"""pearuser's listing selection: pearuser.listing.select selects paths in a listing read again since
it was last drawn, as after a run off the frame, and refuses a path from another folder. A folder
read lists folders first, by name with case ignored; a symlink is a folder when its target is; a
pipe or a symlink to one is listed without being opened; an unreadable folder is a problem. A
listing coming back to a folder, by any way, lands on the entry it was on. The sidebar's tree
opens a folder in place, its entries under it a depth in, and never leaves its root; read again it
keeps the cursor's path and shows what changed in opened folders. Usage: test.py. Needs odin, cargo,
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


tree = scratch + "/tree"
for path in ("one/deep/x", "one/deep/y", "two/inner", "three"):
    os.makedirs(f"{tree}/{path}")


def spots(*steps):
    return run("spots", tree, *steps)[1]


check(spots("cursor:three", "go:" + tree + "/one", "up") == ["three", "deep", "one"],
      "up from a folder lands on that folder")
check(spots("cursor:two", "go:" + tree + "/one", "back", "forward") == ["two", "deep", "two", "deep"],
      "back and forward land where the cursor was")
check(spots("go:" + tree + "/one/deep", "cursor:y", "go:" + tree, "go:" + tree + "/one/deep") == ["x", "y", "one", "y"],
      "a folder gone to again lands where the cursor was")
check(spots("go:" + tree + "/one/deep", "cursor:y", "new:" + tree + "/one/deep") == ["x", "y", "y"],
      "a new listing of a folder lands where a closed one left it")
check(spots("cursor:two", "go:" + tree, "refresh") == ["two", "two", "two"],
      "going to the shown folder, or reading it again, keeps the cursor")
check(run("spots", tree + "/two", "go:" + tree)[1] == ["two"],
      "a folder never shown, gone up to, lands on the child on the way")


def tree_rows(*steps):
    """The helper's rows after each step, each step's a list."""
    shown, current = [], None
    for line in run("tree", tree, *steps)[1]:
        if line.startswith("root "):
            current = [line]
            shown.append(current)
        else:
            current.append(line)
    return shown


one = tree + "/one"
check(tree_rows("toggle:" + one) == [["root " + tree, "one", " deep", "three", "two", "cursor one"]],
      "a folder opens in place, its entries under it, the root kept")
check(tree_rows("toggle:" + one, "toggle:" + one + "/deep", "toggle:" + one)[2] == ["root " + tree, "one", "three", "two", "cursor one"],
      "a folder closed hides all under it")
check(tree_rows("toggle:" + one, "toggle:" + one + "/deep", "toggle:" + one, "toggle:" + one)[3]
      == ["root " + tree, "one", " deep", "  x", "  y", "three", "two", "cursor one"],
      "a folder opened again shows the folders under it that were open")
check(tree_rows("cursor:" + tree + "/two", "toggle:" + one)[1][-1] == "cursor two",
      "opening a folder above the cursor keeps it on its row")
open(one + "/deep/new", "w").close()
try:
    check(tree_rows("toggle:" + one, "toggle:" + one + "/deep", "cursor:" + one + "/deep/y", "refresh")[3]
          == ["root " + tree, "one", " deep", "  x", "  y", "  new", "three", "two", "cursor y"],
          "read again, an opened folder shows a new file and the cursor keeps its path")
finally:
    os.remove(one + "/deep/new")
os.chmod(tree + "/two", 0)
if os.access(tree + "/two", os.R_OK):
    print("skip an unreadable opened folder says why: running as root")
else:
    check(tree_rows("toggle:" + tree + "/two")[0][3].startswith("two problem "),
          "an unreadable opened folder says why")
os.chmod(tree + "/two", 0o700)

filtered = scratch + "/filtered"
os.makedirs(filtered + "/sub")
for name in ("A.PNG", "b.txt", "c.png.txt"):
    open(f"{filtered}/{name}", "w").close()
check(subprocess.run([helper, "globs", filtered, "*.png"], capture_output=True, text=True, timeout=10).stdout.splitlines()
      == ["folder sub", "file A.PNG", "none", "folder sub", "file A.PNG", "file b.txt", "file c.png.txt"],
      "a file dialog's filter leaves out the files matching none of its globs, case ignored, folders kept; none set shows all")

sys.exit(1 if headless.failures else 0)
