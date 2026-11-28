#!/usr/bin/env python3
"""pearuser's fff index, through rust-util-deps: a file and a folder are found by a fuzzy query,
git status comes with a file, the index moves to another folder, grep finds a line by its text
with its number from 1, any list of texts is matched best first, and the memory weights were measured at fff's pinned commit. Usage: test.py. Needs odin, cargo and git."""
import os, re, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_fff/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)


def run(*words):
    """The helper's lines."""
    return subprocess.run([helper, *words], capture_output=True, text=True, check=True).stdout.splitlines()


def files(folder, names):
    for name in names:
        os.makedirs(os.path.dirname(f"{folder}/{name}"), exist_ok=True)
        with open(f"{folder}/{name}", "w") as file:
            file.write(name)


project, other = scratch + "/project", scratch + "/other"
files(project, ["src/archives.odin", "src/picker.odin", "docs/readme.txt"])
files(other, ["notes/elsewhere.txt"])
with open(project + "/docs/lines.txt", "w") as file:
    file.write("first\nsecond Needle here\nthird\n")
git = ["git", "-C", project, "-c", "user.name=t", "-c", "user.email=t@t"]
subprocess.run([*git, "init", "-q"], check=True)
subprocess.run([*git, "add", "."], check=True)
subprocess.run([*git, "commit", "-q", "-m", "first"], check=True)
with open(project + "/src/picker.odin", "a") as file:
    file.write(" changed")

frecency = scratch + "/frecency"
found = run("files", project, frecency, "pckr")
check(found[:1] == ["src/picker.odin modified"], "a file is found by a fuzzy query, with its git status")
check(run("files", project, frecency, "archives")[:1] == ["src/archives.odin clean"], "a file git holds unchanged is clean")
check(run("folders", project, frecency, "docs")[:1] == ["docs/"], "a folder is found by a fuzzy query")
check([line.split()[0] for line in run("moved", project, other, frecency, "elsewhere")][:1] == ["notes/elsewhere.txt"], "the index moves to another folder, as the workspace does")

grepped = run("grep", project, frecency, "needle")
check(grepped == ["docs/lines.txt:2: second Needle here [Needle]"],
      "grep finds a line by its text, case-blind for a lowercase query, its number from 1, the bytes it matched, every page searched")
check(run("grep", project, frecency, "NEEDLE") == [], "a query with capitals matches its case")

check(run("fuzzy", "pckr", "archives.odin", "picker.odin", "pack.txt") == ["picker.odin"],
      "a list of texts is matched by fff's matcher, only what matches")
check(run("fuzzy", "read", "src/readme.txt", "readme.txt")[0] == "readme.txt", "the best match comes first")

pin = re.search(r'fetch fff "[^"]*" \\\n\s*"([0-9a-f]+)"', open(f"{repository}/pearuser/download-deps.sh").read()).group(1)
measured = re.search(r'FINDER_FFF_COMMIT :: "([0-9a-f]+)"', open(f"{repository}/pearuser/src/finder.odin").read()).group(1)
check(pin == measured, "finder.odin's memory weights were measured at fff's pin (else run pearuser/tools/fff_memory)")

sys.exit(1 if headless.failures else 0)
