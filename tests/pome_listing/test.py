#!/usr/bin/env python3
"""pome's listings: a folder opens as text, an entry a line, a folder's ending in /. A save
applies the edits: a changed line renames, a line gone goes to the trash, a new line makes a file
or, ending in /, a folder; a name with a / inside is refused. enter on a line opens its entry. An
unedited listing follows its folder. The files view keeps its folder while another shows. Usage: test.py. Needs odin, cargo, and ../build.sh pome run
once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_listing/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)


def plan(old, typed):
    return subprocess.run([helper, "plan", *old, "--", *typed], capture_output=True, text=True, check=True).stdout.split()


def run(*steps):
    environment = dict(os.environ, HOME=scratch, XDG_CONFIG_HOME=scratch + "/config", XDG_STATE_HOME=scratch + "/state",
                       XDG_DATA_HOME=scratch + "/.local/share")
    output = subprocess.run([helper, *steps], capture_output=True, timeout=30, cwd=scratch, env=environment).stdout.decode()
    return [tuple(row.split("\t")) for row in output.splitlines()]


check(plan(["a", "b", "c"], ["a", "x", "c"]) == ["b>x"], "a changed line renames its entry")
check(plan(["a", "b", "c"], ["a", "c"]) == ["-b"], "a line gone is trashed")
check(plan(["a", "c"], ["a", "n", "c", "d/"]) == ["+n", "+d/"], "a new line is made")
check(plan(["a", "b", "c"], ["x", "b"]) == ["a>x", "-c"], "renames pair in order between the names kept")
check(plan(["a"], ["a", "a"]) == "a is there twice".split(), "a name twice is refused")
check(plan(["a"], ["a", "d/e"]) == "d/e: a name has a / only at its end; mv moves".split(), "a name with a / inside is refused")

folder = scratch + "/folder"
os.makedirs(folder + "/sub")
for name in ("b.txt", "c.txt"):
    open(f"{folder}/{name}", "w").close()

check(run(f"open {folder}")[0][:3] == (folder, "false", "sub/|b.txt|c.txt|"), "a folder opens as its entries, folders first")
saved = run(f"open {folder}", "set made/|new.txt|sub/|renamed.txt|", "save")[-1]
check(sorted(os.listdir(folder)) == ["made", "new.txt", "renamed.txt", "sub"], "a save renames, trashes and makes")
check(os.path.exists(scratch + "/.local/share/Trash/files/c.txt"), "a trashed entry is in the trash")
check(saved[:3] == (folder, "false", "made/|sub/|new.txt|renamed.txt|"), "after a save the listing is read again, unmodified")
check(run(f"open {folder}", "caret 2", "enter")[-1][0] == folder + "/sub", "enter opens the entry on the caret's line")
check(run(f"open {folder}", "caret 2", "enter", f"open {folder}/new.txt", "show_kind files")[-1][0] == folder + "/sub",
      "files keeps its folder while the editor shows")
check(run(f"open {folder}", "caret 2", "enter", "back")[-1][0] == folder, "back in files goes to the folder before")
check(run(f"open {folder}", "set x|", f"open {folder}/sub")[-1][3] == "save or undo the listing's edits first", "an edited listing is not left")
open(folder + "/late.txt", "w").close()
followed = run(f"open {folder}", "touch late2.txt", "follow")[-1]
check("late2.txt" in followed[2], "an unedited listing follows its folder")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
