#!/usr/bin/env python3
"""A text's workspace, which its language servers' roots stay within: the child of a :parents
folder that holds it, else the nearest folder above it with a marker, outside :skip, else its own
folder. Usage: test.py. Needs odin, cargo, and ../build.sh pearuser run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_workspace/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true", "-out:" + helper], check=True)

projects = scratch + "/projects"
for folder in ("x/.git", "x/src/deep", "x/vendor/y/.git", "x/vendor/y/src", "loose/a", "bare/sub"):
    os.makedirs(f"{projects}/{folder}")
os.makedirs(scratch + "/bare/.jj")


def workspace(path, markers=".git .jj", parents="", skip=""):
    return subprocess.run([helper, markers, parents, skip, path], capture_output=True, text=True, check=True).stdout.strip()


check(workspace(f"{projects}/x/src/deep/a.rs") == f"{projects}/x", "the nearest folder above with a marker")
check(workspace(f"{projects}/x/vendor/y/src/a.c") == f"{projects}/x/vendor/y", "a nested marker is nearer")
check(workspace(f"{projects}/x/vendor/y/src/a.c", skip="vendor") == f"{projects}/x", "a folder inside a skip folder is not one")
check(workspace(f"{projects}/loose/a/b.txt") == f"{projects}/loose/a", "with no marker, its own folder")
check(workspace(f"{projects}/loose/a/b.txt", parents=projects) == f"{projects}/loose", "the child of a parents folder, marker or not")
check(workspace(f"{projects}/x/vendor/y/src/a.c", parents=projects) == f"{projects}/x", "a parents folder comes before markers")
check(workspace(f"{scratch}/bare/sub/c.txt", parents=projects) == f"{scratch}/bare", "outside the parents folders, markers still count")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
