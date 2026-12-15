#!/usr/bin/env python3
"""pome's files view, as oket lists a folder: a filter row, a .. row, then mode, size, date and
name for each entry, folders first. Only names and the filter take edits, and the caret stays on
them. A save renames, trashes the rows marked and makes the new ones. enter goes into a folder or
up from .., files_up lands on the folder left, each folder keeps its caret, an edited listing is
not left, f5 drops the edits, and an unedited listing follows its folder. Usage: test.py. Needs
odin, cargo, and ../build.sh pome run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

COLUMNS = 36  # where every name starts

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_listing/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)
folder = scratch + "/folder"


def fresh():
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder + "/sub")
    for name in ("b.txt", "c.txt", ".hid"):
        open(f"{folder}/{name}", "w").close()


def run(*steps):
    environment = dict(os.environ, HOME=scratch, XDG_CONFIG_HOME=scratch + "/config", XDG_STATE_HOME=scratch + "/state",
                       XDG_DATA_HOME=scratch + "/.local/share")
    output = subprocess.run([helper, f"open {folder}", *steps], capture_output=True, timeout=30, cwd=scratch, env=environment).stdout.decode()
    rows = [row.split("\t") for row in output.splitlines()]
    return [(path, int(line), contents.split("|"), said) for path, line, contents, said in rows]


def names(lines):
    return [line[COLUMNS:] for line in lines[2:] if line]


fresh()
path, line, lines, _ = run()[-1]
check(lines[:2] == ["", ".."] and names(lines) == ["sub/", ".hid", "b.txt", "c.txt"], "a filter row, a .. row, then folders first")
check(lines[2].startswith("drwx") and lines[4].startswith("-rw"), "each row starts with its mode, as ls -la")
check(line == 2, "the caret starts on the first entry")
check(names(run("caret 3", "type x")[-1][2])[1] == ".hidx", "typing on a row goes to its name")
check(run("caret 3", "erase 20")[-1][2][3][:COLUMNS] == run()[-1][2][3][:COLUMNS], "an erase stops at the name: the columns stay")
check(run("caret 3", "type x", "caret 3", "erase 20")[-1][2][3][COLUMNS:] == "", "a name can be erased whole")

fresh()
run("caret 4", "erase 5", "type renamed.txt", "caret 5", "toggle_trash", "caret 2", "new_entry", "type made/", "save")
check(sorted(os.listdir(folder)) == [".hid", "made", "renamed.txt", "sub"], "a save renames, trashes and makes")
check(os.path.exists(scratch + "/.local/share/Trash/files/c.txt"), "a trashed row's entry is in the trash")

fresh()
check(run("caret 2", "enter")[-1][0] == folder + "/sub", "enter on a folder goes into it")
check(run("caret 2", "enter", "caret 1", "enter")[-1][0] == folder, "enter on .. goes up")
up = run("caret 2", "enter", "files_up")[-1]
check(up[0] == folder and up[1] == 2, "files_up lands on the folder left")
check(run("caret 4", f"open {folder}/sub", "back")[-1][1] == 4, "each folder keeps its caret")
check(run("caret 3", "type x", f"open {folder}/sub")[-1][3] == "save or reload the listing's edits first", "an edited listing is not left")
check(names(run("caret 3", "type x", "files_reload")[-1][2])[1] == ".hid", "files_reload drops what was typed")
check(names(run("filter", "type c")[-1][2]) == ["c.txt"], "the filter keeps the names holding it")
check(".hid" not in names(run("toggle_dotfiles")[-1][2]), "dotfiles can be left out")
open(folder + "/late.txt", "w").close()
check("late2.txt" in names(run("touch late2.txt", "follow")[-1][2]), "an unedited listing follows its folder")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
