#!/usr/bin/env python3
"""pome's command line ghosts: the candidates that start with the last word are offered, best
first, then the ops that match it any other way; a folder's ends in /, an op's in a space; a word not begun has none. Usage: test.py. Needs
odin, cargo, and ../build.sh pome run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_command_line/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)
os.makedirs(scratch + "/alpha")
for name in ("alpine.txt", "a.txt", "salad.txt"):
    open(f"{scratch}/{name}", "w").close()


def ghosts(*texts):
    environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config")
    output = subprocess.run([helper, scratch + "/a.txt", *texts], capture_output=True, text=True, timeout=30, env=environment, check=True).stdout
    return [[word.strip('"') for word in row.split("\t")[1:]] for row in output.splitlines()]


paths = ghosts("open ./al")[0]
check(sorted(paths) == ["alpha/", "alpine.txt"], "only the entries that start with the word are offered; a folder's ends in /")
check(ghosts("open ./sal")[0] == ["salad.txt"] and ghosts("open ./lad")[0] == [], "a path matching only fuzzily is not offered")
check(all(name.startswith("pick") and name.endswith(" ") for name in ghosts("pick")[0]) and ghosts("pick")[0], "an op's name ends in a space")
offered = ghosts("diag")[0]
starts = [name.startswith("diag") for name in offered]
check("next_diagnostic " in offered and starts == sorted(starts, reverse=True), "an op matching any other way is offered, after the names that start with the word")
check("format " in ghosts("fmt")[0], "an op is offered for a short form, also when a program has that name")
check(ghosts("undo")[0] == [], "an op's whole name has none")
check(ghosts("open ./")[0] == [], "a word not begun has none")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
