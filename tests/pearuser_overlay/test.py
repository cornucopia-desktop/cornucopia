#!/usr/bin/env python3
"""pearuser's Lua overlay, kept by libpearline: an edit to a shipped op is saved into the user's one
file as its replacement and used at once; toggle_op puts the shipped op back and yours again; an op
taken out of the overlay, or edited back to the shipped one, leaves the user's file; a new op goes
into it. Below a line, the overlay shows the rest of the user's file, saved as edited. An edit
save cannot keep, outside the ops or taking out a shipped op, is refused. lua_edit shows its one
tab, named apart from the plain file. A --DISABLED shipped op is no op until the user's file has
its own, so its word runs the program of that name; toggle_op copies it in, saving keeps it, and
toggling again disables it. The shipped Lua never changes. A user's file with a syntax error opens as plain text, and saving it loads it. Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
version = open(f"{repository}/pearuser/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_overlay/helper", f"-collection:libs={repository}/libs", "-out:" + helper,
                f"-define:VERSION={version}"], check=True)

config = scratch + "/config"
os.makedirs(config + "/pearuser")
os.makedirs(config + "/helix")
with open(config + "/helix/languages.toml", "w") as file:
    file.write('[[language]]\nname = "lua"\nlanguage-servers = []\n')  # no server starts, nor says so
user_file = config + "/pearuser/pearline.lua"
environment = dict(os.environ, XDG_CONFIG_HOME=config)


def run(*steps, environment=environment):
    """The status line after each step."""
    done = subprocess.run([helper, scratch, *steps], capture_output=True, text=True, env=environment, timeout=60)
    return done.stdout.split("\n")[:-1]


def user_text():
    with open(user_file) as file:
        return file.read()


SHIPPED_SAY = 'host.say(select("#", ...) > 0 and table.concat({ ... }, " ") or line_input())'
MINE_SAY = 'host.say("mine: " .. (select("#", ...) > 0 and table.concat({ ... }, " ") or line_input()))'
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

before = user_text()
status = run("edit", "function helpers.lines(text)", "function helpers.lines(text, more)")
check(status[1].startswith("not saved: line ") and user_text() == before,
      "an edit outside the ops is refused, not lost, and the user's file stays")

status = run("edit", "function pearline.go_up(", "function pearline.go_upward(")
check(status[1] == "not saved: pearline.go_up is shipped: it can be replaced, not taken out" and user_text() == before,
      "a shipped op taken out is refused")

run("edit", SHIPPED_SAY, MINE_SAY)
run("edit", MINE_SAY, SHIPPED_SAY)
check("pearline.say(" not in user_text() and "pearline.shout(" in user_text(),
      "an op edited back to the shipped one leaves the user's file")

status = run("line", "lua_edit", "tabs")
check(status[2] == "1 pearline-overlay", "lua_edit again shows the one overlay tab, named apart from the plain file")

with open(user_file, "w") as file:
    file.write('local loudness = "quiet"\nfunction pearline.shout() return loudness end\n')
status = run("edit", '"quiet"', '"loud"')
check(status[1].startswith("saved ") and 'local loudness = "loud"' in user_text(),
      "the user's own Lua shows below the line, and an edit there is saved")

before = user_text()
status = run("edit", "function pearline.shout()", "function pearline.say() end\nfunction pearline.shout()")
check(status[1].startswith("not saved: pearline.say is shipped: edit it above") and user_text() == before,
      "a shipped op written below the line is refused")

status = run("edit", "return loudness end", "return loudness")
check(status[1].startswith("not saved: overlay:") and user_text() == before,
      "a syntax error below the line is refused, with its line in the overlay, and nothing is written")

with open(user_file, "w") as file:
    file.write("function pearline.broken(\n")
status = run()
check(status[0].startswith("syntax error, please fix: ") and status[1:] == ["plain text"],
      "a user's file with a syntax error opens as plain text, and the status line says to fix it")

os.makedirs(scratch + "/bin")
with open(scratch + "/bin/rename_symbol", "w") as file:
    file.write("#!/bin/sh\necho program >&2\nexit 1\n")  # a program's stderr goes to the workspace terminal
os.chmod(scratch + "/bin/rename_symbol", 0o755)
programs = dict(environment, PATH=scratch + "/bin:" + os.environ["PATH"])
with open(user_file, "w") as file:
    file.write("")
status = run("line", "rename_symbol a b", "terminal", environment=programs)
check(status[2] == "program", "a --DISABLED shipped op is no op: the program of its name runs")
with open(user_file, "w") as file:
    file.write('function pearline.rename_symbol(old, new) host.say("mine " .. old .. " " .. new) end\n')
status = run("line", "rename_symbol a b", environment=programs)
check(status[1:] == ["mine a b"], "the user's file enables a --DISABLED op by having its own")

with open(user_file, "w") as file:
    file.write("")
status = run("toggle", "function pearline.rename_symbol(", "line", "rename_symbol a b", environment=programs)
check("function pearline.rename_symbol(" in user_text() and status[2] == "no language server follows this tab",
      "toggling a --DISABLED op copies it into the user's file, which enables it")
run("edit", SHIPPED_SAY, MINE_SAY)
check("function pearline.rename_symbol(" in user_text(), "saving the overlay keeps the enabled copy, though it is as shipped")
status = run("toggle", "function pearline.rename_symbol(", "line", "rename_symbol a b", "terminal", environment=programs)
check("--IGNORE" in user_text() and status[3] == "program", "toggling it again disables it")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
