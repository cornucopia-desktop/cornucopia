#!/usr/bin/env python3
"""pearuser's copy, move and trash: nothing is ever overwritten, and the trash is the freedesktop
one other programs read. Usage: test.py. Needs odin, and ../build.sh run once for the libs."""
import os, subprocess, sys, tempfile, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_operations/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)
data = scratch + "/data"
environment = dict(os.environ, XDG_DATA_HOME=data)


def run(*words):
    """The helper's lines."""
    return subprocess.run([helper, *words], capture_output=True, text=True, check=True, env=environment).stdout.splitlines()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)


def read(path):
    with open(path) as file:
        return file.read()


source, target = scratch + "/source", scratch + "/target"
write(source + "/a", "new a")
write(source + "/b", "new b")
write(target + "/b", "old b")

lines = run("copy", target, source + "/a", source + "/b")
check(lines[0].startswith("problem"), "a copy onto a name already there is refused")
check(not os.path.exists(target + "/a") and read(target + "/b") == "old b", "a refused copy does nothing at all")

lines = run("move", target, source + "/b")
check(lines[0].startswith("problem") and read(target + "/b") == "old b" and os.path.exists(source + "/b"),
      "a move onto a name already there is refused and moves nothing")

write(scratch + "/other/a", "other a")
lines = run("copy", target, source + "/a", scratch + "/other/a")
check(lines[0].startswith("problem") and not os.path.exists(target + "/a"), "two paths with one name are refused")

lines = run("copy", source, source)
check(lines[0].startswith("problem"), "a folder is not copied into itself")

lines = run("move", target, source + "/a")
check(lines == ["ok", target + "/a"] and read(target + "/a") == "new a" and not os.path.exists(source + "/a"),
      "a move puts the file under its own name and gives back where")

write(scratch + "/one/c d", "first")
write(scratch + "/two/c d", "second")
lines = run("trash", scratch + "/one/c d", scratch + "/two/c d")
files = data + "/Trash/files"
check(lines == ["ok", files + "/c d", files + "/c d.2"], "a second trashed file of one name gets a name of its own")
check(read(files + "/c d.2") == "second", "the trashed file keeps its bytes")
info = read(data + "/Trash/info/c d.2.trashinfo").splitlines()
check(info[0] == "[Trash Info]" and info[1] == "Path=" + scratch + "/two/c%20d" and info[2].startswith("DeletionDate="),
      "the .trashinfo has the spec's header, escaped Path and DeletionDate")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
