#!/usr/bin/env python3
"""pome's files view, as oket lists a folder: a .. row, then mode, size, date and
name for each entry, folders first. Up and down put the caret at
the end of a name. A mode's rwx flags edited are set on save; other edits to a row's columns are
ignored. A save renames, trashes the rows marked and makes the new ones. enter goes into a folder or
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
    return [(path, int(line), contents.split("|"), said, int(top)) for path, line, contents, said, top in rows]


def names(lines):
    return [line[COLUMNS:] for line in lines[lines.index("..") + 1:] if line]


fresh()
path, line, lines, _, _ = run()[-1]
check(lines[0] == ".." and names(lines) == ["sub/", ".hid", "b.txt", "c.txt"], "a .. row, then folders first")
check(lines[1].startswith("drwx") and lines[3].startswith("-rw"), "each row starts with its mode, as ls -la")
with open(folder + "/b.txt", "wb") as file:
    file.write(b"x" * 3000)
sizes = [line[11:20].strip() for line in run()[-1][2][1:4]]
check(sizes[1:] == ["0", "3.0K"], "sizes read as ls -h has them")
check(line == 1, "the caret starts on the first entry")
down = run("row_down")[-1]
check(down[1] == 2 and names(run("row_down", "type x")[-1][2])[1] == ".hidx", "down puts the caret at the end of the next name")
check(run("row_down", "row_up", "row_up")[-1][1] == 0, "up goes over the .. row too")
check(run("type x")[-1][2][1].endswith("subx/"), "on a folder's row the caret stops before its /")
check(run("row_down", "row_down", "row_down")[-1][4] == 0, "stepping rows leaves the view where it is while the caret shows")
saved = run("column 2", "type zz", "save")[-1]
check(saved[3] == "0 modes set, 0 renamed, 0 trashed, 0 made" and sorted(os.listdir(folder)) == [".hid", "b.txt", "c.txt", "sub"], "edits to a row's columns are ignored")
check(run("at 3 20", "type zz", "caret 3", "type x", "save")[-1][3].startswith("not saved: a row's columns and name were both edited"),
      "a row whose columns shifted and name changed refuses the save")
check(run("at 3 4", "erase 1", "type x", "caret 3", "type x", "save")[-1][3] == "1 modes set, 1 renamed, 0 trashed, 0 made",
      "a mode edited in place and a name edited both count")
fresh()
b = folder + "/b.txt"
os.chmod(b, 0o4644)
check(run("at 3 4", "erase 1", "type x", "save")[-1][3].startswith("1 modes set") and os.stat(b).st_mode & 0o7777 == 0o4744,
      "a mode's rwx flags edited are set; setuid, not shown, stays")
check(run("at 3 4", "erase 1", "type q", "save")[-1][3].startswith("0 modes set") and os.stat(b).st_mode & 0o7777 == 0o4744,
      "a mode slot holding anything but its letter or - is ignored")
check(run("caret 2", "type \n", "save")[-1][3].startswith("not saved: a row was split or joined"), "a split row refuses the save")

fresh()
run("caret 3", "erase 5", "type renamed.txt", "caret 4", "trash_toggle", "caret 2", "new_entry", "type made/", "save")
check(sorted(os.listdir(folder)) == [".hid", "made", "renamed.txt", "sub"], "a save renames, trashes and makes")
check(os.path.exists(scratch + "/.local/share/Trash/files/c.txt"), "a trashed row's entry is in the trash")

fresh()
umask = os.umask(0)
os.umask(umask)
added = run("caret 2", "new_entry")[-1]
check(added[1] == 3 and added[2][3].startswith("-" + "".join("rwx"[i % 3] if (0o666 & ~umask) >> (8 - i) & 1 else "-" for i in range(9))),
      "a new row comes under the caret's with a new file's mode")
check(len(run("at 2 37", "new_entry")[-1][2]) == len(run()[-1][2]), "inside a name, short of its end, no row comes")
run("caret 2", "new_entry", "at 3 6", "erase 1", "type w", "at 3 50", "type script.sh", "save")
check(os.stat(folder + "/script.sh").st_mode & 0o777 == (0o666 & ~umask) | 0o020, "a new row's mode edited is set once it is made")

fresh()
check(run("caret 1", "enter")[-1][0] == folder + "/sub", "enter on a folder goes into it")
check(run("caret 1", "enter", "caret 0", "enter")[-1][0] == folder, "enter on .. goes up")
up = run("caret 1", "enter", "files_up")[-1]
check(up[0] == folder and up[1] == 1, "files_up lands on the folder left")
check(run("caret 3", f"open {folder}/sub", "back")[-1][1] == 3, "each folder keeps its caret")
check(run("caret 2", "type x", f"open {folder}/sub")[-1][3] == "save or reload the listing's edits first", "an edited listing is not left")
check(names(run("caret 2", "type x", "files_reload")[-1][2])[1] == ".hid", "files_reload drops what was typed")
check(run("find")[-1][3] == "", "ctrl+f's find opens on the listing")
check(run("caret 2", "extend_selection down", "say %s")[-1][3] == f"{folder}/.hid {folder}/b.txt", "in files, %s is the selected entries' paths")
subprocess.run(["git", "init", "-q", folder], check=True)
with open(folder + "/.gitignore", "w") as file:
    file.write("c.txt\n")
check("c.txt" not in names(run("files_reload")[-1][2]), "what git ignores is left out")
check("c.txt" in names(run("ignored_toggle")[-1][2]), "and shown again on asking")
check(not run("caret 2", "new_entry", "files_enter", "save")[-1][3].startswith("not saved"), "enter on a row with no entry splits nothing")
open(folder + "/late.txt", "w").close()
check("late2.txt" in names(run("touch late2.txt", "follow")[-1][2]), "an unedited listing follows its folder")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
