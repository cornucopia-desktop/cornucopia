#!/usr/bin/env python3
"""pearuser's Lua overlay, kept by libpearline: an edit to a shipped op is saved into the user's one
file as its replacement and used at once; toggle_op puts the shipped op back and yours again; an op
taken out of the overlay leaves the user's file; a new op goes into it. The shipped Lua never
changes. A user's file with a syntax error opens as plain text, and saving it loads it. Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_overlay/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)

config = scratch + "/config"
os.makedirs(config + "/pearuser")
user_file = config + "/pearuser/pearline.lua"
environment = dict(os.environ, XDG_CONFIG_HOME=config)


def run(*steps):
    """The status line after each step."""
    done = subprocess.run([helper, scratch, *steps], capture_output=True, text=True, env=environment, timeout=60)
    return done.stdout.split("\n")[:-1]


def user_text():
    with open(user_file) as file:
        return file.read()


SHIPPED_SAY = 'pearuser.say(select("#", ...) > 0 and table.concat({ ... }, " ") or line_input())'
MINE_SAY = 'pearuser.say("mine: " .. (select("#", ...) > 0 and table.concat({ ... }, " ") or line_input()))'
status = run("edit", SHIPPED_SAY, MINE_SAY, "line", "say hi")
check(status[2] == "mine: hi", "an edited shipped op is used once saved")
check("function pearline.say(" in user_text() and "mine: " in user_text() and "function pearline.go_up" not in user_text(),
      "only the edited op is written into the user's file")

status = run("toggle", "mine: ", "line", "say hi")
check("--IGNORE" in user_text() and status[2] == "hi", "toggle_op puts the shipped op back, the user's text kept")

status = run("toggle", SHIPPED_SAY, "line", "say hi")
check("--IGNORE" not in user_text() and status[2] == "mine: hi", "toggle_op again uses the user's op")

status = run("edit", "function pearline.say(", "function pearline.shout(", "line", "echo hi | shout")
check("pearline.say(" not in user_text() and status[2] == "mine: hi",
      "an op taken out of the overlay leaves the user's file, and a new op goes into it")

with open(user_file, "w") as file:
    file.write("function pearline.broken(\n")
status = run()
check(status[0].startswith("syntax error, please fix: ") and status[1:] == ["plain text"],
      "a user's file with a syntax error opens as plain text, and the status line says to fix it")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
