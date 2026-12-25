#!/usr/bin/env python3
"""pome's pearline pane: each line entered in the command line is a run, kept with what it gave
and what it said; a bind's line is not one; back and forward step runs while the command line is
typed in; the oldest run goes past the cap. Usage: test.py. Needs odin, cargo, rg, fd, and
../build.sh pome run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_pane/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)
with open(scratch + "/a.txt", "w") as file:
    file.write("one\n")


config_home = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
mise_config = os.environ.get("MISE_CONFIG_DIR") or config_home + "/mise"  # rg and fd can be mise's shims


def run(*steps, opened="a.txt"):
    environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config", MISE_CONFIG_DIR=mise_config)
    output = subprocess.run([helper, f"{scratch}/{opened}", *steps], capture_output=True, timeout=30, cwd=scratch, env=environment).stdout.decode()
    return [tuple(row.split("\t")) for row in output.splitlines()]


check(run("enter echo hi")[-1] == ("1", "1", "echo hi", "hi"), "a line entered is a run, shown, with what it gave")
check(run("enter %nope")[-1] == ("1", "1", "%nope", "%nope is no shorthand"), "a line's problem is kept with its run")
check(run("enter echo out; echo bad >&2; exit 3")[-1][3] == "bad|out", "a failed run keeps all its stderr with its output")
check(run("enter echo warn >&2; echo out")[-1][3] == "warn|out", "a run that succeeds keeps its stderr too")
os.makedirs(scratch + "/project/.git")
os.makedirs(scratch + "/project/src")
open(scratch + "/project/src/c.txt", "w").close()
check(run("enter pwd", opened="project/src/c.txt")[-1][3] == scratch + "/project", "a line runs in the shown document's workspace")
check(run("enter echo %w", opened="project/src/c.txt")[-1][3] == scratch + "/project", "%w is the shown document's workspace")
results = run("enter printf 'x.c:1: a\\nnoise\\ny.c:2: b\\n'", "result next", "result next", "result next", "result previous")
check([row[0] for row in results[1:]] == [scratch + "/x.c:1", scratch + "/y.c:2", "none", scratch + "/x.c:1"], "alt+n and alt+p walk the shown run's rows with links, skipping the rest")
check(run("bind echo hi")[-1] == ("0",), "a bind's line is no run")
stepped = run("enter echo one", "enter echo two", "typing", "bind back", "bind back", "bind forward")
check([row[1] for row in stepped[-3:]] == ["1", "1", "2"], "back and forward step the runs while the command line is typed in")
check(run(*[f"enter echo {n}" for n in range(17)])[-1][:3] == ("16", "16", "echo 16"), "past 16 runs the oldest goes")
with open(scratch + "/b.txt", "w") as file:
    file.write("x\nneedle here\n")
check(run("enter grep needle")[-1][3] == "./b.txt:2:1:needle here", "grep gives PATH:LINE:COLUMN:TEXT rows")
check(run("enter grep zzqqxx")[-1][3] == "nothing holds zzqqxx", "grep with no match says so")
check(run("enter files b.t")[-1][3] == "./b.txt", "files gives the paths whose names hold the pattern")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
