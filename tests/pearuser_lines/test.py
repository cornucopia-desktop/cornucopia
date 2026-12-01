#!/usr/bin/env python3
"""pearuser's lines, as libs/libpearline/README.md says: bash with ops run in pearuser, pipes
between them, the last output for t0, %shorthands, waits that resume the line, the user's Lua replacing shipped ops unless
--IGNORE follows, the time limit, and each folder's listing shape from the nearest folder with one. Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
version = open(f"{repository}/pearuser/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_lines/helper", f"-collection:libs={repository}/libs", "-out:" + helper,
                f"-define:VERSION={version}"], check=True)

workspace = scratch + "/work space"
os.makedirs(workspace + "/into")
open(workspace + "/a.txt", "w").close()
config = scratch + "/config"
os.makedirs(config + "/pearuser")
with open(config + "/pearuser/pearline.lua", "w") as file:
    file.write("""
function pearline.shout() return line_input():upper() end
function pearline.shape_of(folder) return pearuser.listing.shape(folder) end
function pearline.stage() end
function pearline.say(...)
    error("mine")
end
--IGNORE
function pearline.spin() while true do end end
""")


def run(*lines, at=workspace):
    """The status line after start, then the status line and t0's output after each line, the
    workspace at."""
    environment = dict(os.environ, XDG_CONFIG_HOME=config)
    done = subprocess.run([helper, at, *lines], capture_output=True, text=True, env=environment, timeout=60)
    rows = done.stdout.split("\n")
    return rows[0], [row.split("\t") for row in rows[1:len(lines) + 1]]


start, ran = run("echo hi | tr a-z A-Z",
             "echo hi | shout",
             "printf '[%s]' %w",
             "say $((1 + 2)) ~",
             "false || say fell back",
             "echo %nope",
             "copy a.txt into/",
             "spin")
status = [start] + [row[0] for row in ran]
output = [None] + [row[1] for row in ran]
check(status[0] == "your Lua replaces pearline's stage", "a user's op that has a shipped op's name is said at start")
check(status[5] == "fell back", "a user's op with --IGNORE after it leaves the shipped one in use")
check(output[1] == "HI" and status[1] == "", "a piece runs in bash and its last output goes to t0")
check(output[2] == "HI", "a user's op reads what a piece pipes into it")
check(output[3] == f"[{workspace}]", "a shorthand is one word however many spaces it has; a quoted %s is not one")
check(status[4] == "3 " + os.environ["HOME"], "an op step's words are expanded by bash while the line waits")
check(status[5] == "fell back", "|| runs after a step that failed")
check(status[6] == "%nope is no shorthand", "an unknown shorthand stops the line before anything runs")
check(output[7] == workspace + "/into/a.txt" and os.path.exists(workspace + "/into/a.txt"),
      "a file operation waits off the frame and gives where the file is now")
check(status[8] == "a line ran past its 1 second limit", "a line past its time is stopped")

with open(config + "/pearuser/pearuser.conf", "w") as file:
    file.write(f"""(bookmark :path "{workspace}/a")   ; mine
(bookmark
    :path "~/x/")
(bookmark :path "{workspace}/kept")
""")
start, ran = run(f"unbookmark '{workspace}/a'", "unbookmark ~/x", f"unbookmark '{workspace}/gone'")
with open(config + "/pearuser/pearuser.conf") as file:
    left = file.read()
check(left == f'(bookmark :path "{workspace}/kept")\n' and ran[0][0] == "" and ran[1][0] == "",
      "unbookmark finds a bookmark however it is written: a comment after it, over lines, with ~")
check(ran[2][0] == f"no bookmark of {workspace}/gone in {config}/pearuser/pearuser.conf",
      "unbookmark of a folder with no bookmark says so")

for folder in ("a", "c"):
    os.makedirs(f"{workspace}/{folder}", exist_ok=True)
with open(config + "/pearuser/pearuser.conf", "w") as file:
    file.write(f"""(bookmark :path "{workspace}/a")   ; mine
(bookmark
    :path "~/x/")
; between
(bookmark :path "{workspace}/c")
""")
start, ran = run(f"move_bookmark '{workspace}/c' 1", f"move_bookmark '{workspace}/gone' 1")
with open(config + "/pearuser/pearuser.conf") as file:
    moved = file.read()
check(moved == f"""(bookmark :path "{workspace}/c")   ; mine
(bookmark :path "{workspace}/a")
; between
(bookmark :path "~/x")
""" and ran[0][0] == "", "a moved bookmark takes its new place, each form keeping its spot, comments where they were")
check(ran[1][0] == f"no bookmark of {workspace}/gone", "moving a folder with no bookmark says so")

start, ran = run(f"bookmark '{workspace}/into' '{workspace}/into' '{workspace}/c/'")
with open(config + "/pearuser/pearuser.conf") as file:
    added = file.read()
check(added == moved + f'(bookmark :path "{workspace}/into")\n' and ran[0][0] == "",
      "bookmark takes many folders, and one there already, however written, is not added again")

for folder in ("pictures/trips", "pictures2"):
    os.makedirs(f"{workspace}/{folder}", exist_ok=True)
with open(config + "/pearuser/pearuser.conf", "w") as file:
    file.write(f'(listing :folder "{workspace}/pictures/" :shape grid)\n')
start, ran = run(f"shape_of '{workspace}/pictures/trips'", f"shape_of '{workspace}/pictures2'", f"shape_of '{workspace}'")
check(ran[0][1] == "grid", "a folder with no shape of its own takes the nearest folder's above it")
check(ran[1][1] == "lines", "a folder's shape is not taken by a folder whose name only starts the same")
check(ran[2][1] == "lines", "a folder under no shape of the user's takes the built-in one of /")

with open(config + "/pearuser/pearuser.conf", "w") as file:
    file.write(f"""; mine
(listing :folder "{workspace}/pictures" :shape grid)   ; kept
(listing :folder "/" :shape grid)
""")
start, ran = run(f"shape_of '{workspace}'")
check(ran[0][1] == "grid", "the user's shape of a folder comes before the built-in one")
start, toggled_inner = run("toggle_grid", at=workspace + "/pictures")
start, toggled_outer = run("toggle_grid")
with open(config + "/pearuser/pearuser.conf") as file:
    shaped = file.read()
check(shaped == f"""; mine
(listing :folder "{workspace}/pictures" :shape lines)   ; kept
(listing :folder "/" :shape grid)
(listing :folder "{workspace}" :shape lines)
""" and toggled_inner[0][0] == "" and toggled_outer[0][0] == "",
      "toggle_grid rewrites the folder's own form in its place, comments kept, else adds one at the end")
start, ran = run(f"shape_of '{workspace}/pictures/trips'", f"shape_of '{workspace}/pictures2'")
check(ran[0][1] == "lines" and ran[1][1] == "lines", "the folders under a toggled folder follow it")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
