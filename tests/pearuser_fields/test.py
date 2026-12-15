#!/usr/bin/env python3
"""A text's fields: while a document has them, every edit stays inside the field it touches, a
one-line field takes no line break, the caret rests only on fields, moving the way it went, and
fields follow edits and undo. Replacing the whole text drops them. Usage: test.py. Needs odin,
cargo, and ../build.sh pearuser run once."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
helper = tempfile.mkdtemp() + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_fields/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

# Two rows, "ab: name" style: the names at 4-7 and 15-18 take edits; the ".." row, 8-10, only
# holds the caret.
ROWS = "ab: one|..|cd: two"
FIELDS = "4-7e1,8-10,15-18e1"


def run(*steps, text=ROWS, fields=FIELDS):
    output = subprocess.run([helper, text, fields, *steps], capture_output=True, text=True, timeout=10, check=True).stdout
    shown, caret, spans = output.rstrip("\n").split("\t")
    return shown, int(caret), spans.split()


check(run("at 7", "type s")[0] == "ab: ones|..|cd: two", "typing in a field edits it")
check(run("at 4", "back")[0] == ROWS, "erasing at a field's start leaves the text before it")
check(run("at 6", "word_back")[0] == "ab: e|..|cd: two", "an erase reaching past a field's start is cut to the field")
check(run("at 7", "type x|y")[0] == "ab: onexy|..|cd: two", "a one-line field takes no line break")
check(run("at 9", "type z")[0] == ROWS, "a field that takes no edits takes none")
check(run("at 1")[1] == 7, "a caret put off the fields goes to the end of the one on its line")
check(run("at 12")[1] == 18, "a caret put on a row's columns goes to that row's field")
check(run("at 7", "down")[1] in (8, 9, 10), "moving down stops on a field that only holds the caret")
check(run("at 18", "up", "up")[1] == 7, "moving up keeps going up over the rows")
check(run("at 7", "type s", "undo", "at 7", "type t")[0] == "ab: onet|..|cd: two", "fields follow undo")
check(run("at 7", "type ss")[2][0] == "4-9", "a field grows with what is typed at its end")
check(run("whole x|y", "at 0", "type q")[0] == "qx|y", "replacing the whole text drops the fields")

sys.exit(1 if headless.failures else 0)
