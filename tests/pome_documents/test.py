#!/usr/bin/env python3
"""pome's documents: one per file, UTF-8 only, path:line opens at that line, and back and forward go between
the places shown, as a browser's do. Usage: test.py. Needs odin, cargo, and ../build.sh pome run
once."""
import os, shutil, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_documents/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)

for name in ("a.txt", "b.txt"):
    with open(f"{scratch}/{name}", "w") as file:
        file.write("one\ntwo\nthree\n")
os.mkdir(scratch + "/folder")
with open(scratch + "/latin1.txt", "wb") as file:
    file.write("caf\u00e9\n".encode("latin-1"))


def run(*lines):
    """After each line: its status line and the shown document's path:line:column."""
    environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config")
    output = subprocess.run([helper, scratch + "/a.txt", *lines], capture_output=True, timeout=30, cwd=scratch, env=environment).stdout.decode()
    return [tuple(row.split("\t")) for row in output.splitlines()]


a, b = scratch + "/a.txt", scratch + "/b.txt"
check([row[1] for row in run("open b.txt")] == [f"{b}:1:1"], "open shows a file, relative to the shown document's folder")
check([row[1] for row in run("open b.txt:3", "open a.txt")] == [f"{b}:3:1", f"{a}:1:1"], "path:line puts the caret there; an open file keeps its document and caret")
check([row[1] for row in run("open b.txt:2:3", "back", "forward")] == [f"{b}:2:3", f"{a}:1:1", f"{b}:2:3"], "back and forward go between the places shown")
check(run("open b.txt", "back", "open b.txt:3", "forward")[-1][:2] == ("nothing to go forward to", f"{b}:3:1"), "a new place drops the places forward")
check(run("back")[0][0] == "nothing to go back to", "with no place before, back says so")
opened = run("open folder")[0]
check(opened[0] == "" and opened[1].startswith(f"{scratch}/folder:1:"), "an empty folder opens in files, the caret on ..")
check(run("open latin1.txt")[0][:2] == (f"{scratch}/latin1.txt is not UTF-8 text, so it is not opened", f"{a}:1:1"),
      "a file that is not UTF-8 is refused, not opened empty")
check(run("save")[0][0] == f"saved {a}", "a save writes its file")
changed = run("edit", "touch -d 2001-01-01 a.txt", "save")[2][0]
check(changed.endswith(f"{a} changed on disk") and time.localtime(os.path.getmtime(a)).tm_year == 2001,
      "a save does not write over a file changed on disk since it was opened")
check(run("printf 'new\\n' > a.txt")[0][2:] == ("-", "new"), "an unedited document reads its file again when it changes on disk")
with open(a, "w") as file:
    file.write("one\ntwo\nthree\n")
asked = run("edit", "printf 'one\\ntwo\\n' > a.txt")[1]
check(asked[2:] == ("3", "xone"), "an edited one is not read again, but asked about, with the lines that differ")

with open(a, "w") as file:
    file.write("one\ntwo\nthree\n")
with open(a, "w") as file:
    file.write("one one\ntwo\n")
check(run("find one && put uno")[0][3] == "uno uno", "find TEXT selects every match, and put puts its words in place of each")
check(run("find one && printf uno | put")[0][3] == "uno uno", "put puts its input when given no words")
with open(a, "w") as file:
    file.write("ab\n")
check(run("find ab && printf '%s!' %s | put")[0][3] == "ab!", "%s is the selection")
check(run("find nope")[0][0] == "nope is not found", "find with no match says so")

with open(a, "w") as file:
    file.write("one one\n")
check(run("find one && printf 'a\\nb\\n' | put")[0][3] == "a b", "put with a line for each selection puts one in each")
with open(a, "w") as file:
    file.write("foo(x) foo_bar(y)\n")
check(run("match 'foo\\(' && put 'bar('")[0][3] == "bar(x) foo_bar(y)", "match selects every regular expression match")
check(run("match '('")[0][0].endswith("is no regular expression"), "match says when its pattern is broken")
check(run("say %f %l %d")[0][0] == f"{a} 1 {scratch}", "%f, %l and %d are the shown file, the caret's line and the file's folder")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
