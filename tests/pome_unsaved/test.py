#!/usr/bin/env python3
"""pome's unsaved edits: kept in their workspace's ring, so a later pome in that workspace opens
them again as unsaved edits, its files untouched; a save takes a document out of the ring.
Usage: test.py. Needs odin, cargo, and ../build.sh pome run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_unsaved/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)

project, other = scratch + "/project", scratch + "/other"
for folder in (project + "/.git", other + "/.git"):
    os.makedirs(folder)
a, b, c = project + "/a.txt", project + "/b.txt", other + "/c.txt"
for path in (a, b, c):
    with open(path, "w") as file:
        file.write("one\n")


def run(*steps):
    environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config", XDG_STATE_HOME=scratch + "/state")
    output = subprocess.run([helper, *steps], capture_output=True, timeout=30, cwd=scratch, env=environment).stdout.decode()
    return [tuple(row.split("\t")) for row in output.splitlines()]


run(f"start {b}", "type x", "keep")
check(run(f"start {a}")[-1] == ("2", a, "false", "one|"), "a later pome in the workspace opens its unsaved documents too")
check(run(f"start {b}")[-1] == ("1", b, "true", "xone|"), "a document opens with its unsaved edits, as unsaved")
check(open(b).read() == "one\n", "the file itself is untouched")
check(run(f"start {c}")[-1][0] == "1", "another workspace's ring is not opened")
run(f"start {b}", "save", "keep")
check(run(f"start {a}")[-1][0] == "1" and open(b).read() == "xone\n", "a saved document leaves the ring")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
