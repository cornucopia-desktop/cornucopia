#!/usr/bin/env python3
"""pearuser's lines, as figlibs/libpearline/README.md says: bash with ops run in pearuser, pipes
between them, %shorthands, waits that resume the line, the user's Lua replacing shipped ops unless
--IGNORE follows, and the time limit. Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_lines/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)

workspace = scratch + "/work space"
os.makedirs(workspace + "/into")
open(workspace + "/a.txt", "w").close()
config = scratch + "/config"
os.makedirs(config + "/pearuser")
with open(config + "/pearuser/pearline.lua", "w") as file:
    file.write("""
function pearline.shout() return line_input():upper() end
function pearline.stage() end
function pearline.say(...)
    error("mine")
end
--IGNORE
function pearline.spin() while true do end end
""")


def run(*lines):
    """The status line after start, then after each line."""
    environment = dict(os.environ, XDG_CONFIG_HOME=config)
    done = subprocess.run([helper, workspace, *lines], capture_output=True, text=True, env=environment, timeout=60)
    return done.stdout.split("\n")[:len(lines) + 1]


status = run("echo hi | tr a-z A-Z",
             "echo hi | shout",
             "printf '[%s]' %w",
             "say $((1 + 2)) ~",
             "false || say fell back",
             "echo %nope",
             "copy a.txt into/",
             "spin")
check(status[0] == "your Lua replaces pearline's stage", "a user's op that has a shipped op's name is said at start")
check(status[5] == "fell back", "a user's op with --IGNORE after it leaves the shipped one in use")
check(status[1] == "HI", "a piece runs in bash and its last output goes to the status line")
check(status[2] == "HI", "a user's op reads what a piece pipes into it")
check(status[3] == f"[{workspace}]", "a shorthand is one word however many spaces it has; a quoted %s is not one")
check(status[4] == "3 " + os.environ["HOME"], "an op step's words are expanded by bash while the line waits")
check(status[5] == "fell back", "|| runs after a step that failed")
check(status[6] == "%nope is no shorthand", "an unknown shorthand stops the line before anything runs")
check(status[7] == workspace + "/into/a.txt" and os.path.exists(workspace + "/into/a.txt"),
      "a file operation waits off the frame and gives where the file is now")
check(status[8] == "a line ran past its 1 second limit", "a line past its time is stopped")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
