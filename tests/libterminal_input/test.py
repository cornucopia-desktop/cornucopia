#!/usr/bin/env python3
"""libterminal's keys and mouse, as ghostty encodes them in the modes the program sets: ctrl and
shift reach the arrows and return, application cursor keys and kitty's protocol change what keys
send, and a program that takes the mouse gets a drag but no bare move it did not ask for. Usage:
test.py. Needs odin, and ../build.sh run once for the libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libterminal_input/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

shell = scratch + "/shell"
with open(shell, "w") as script:
    script.write('#!/bin/sh\nprintf "$MODES"\nstty raw -echo\nprintf ready\nexec cat > "$KEPT"\n')
os.chmod(shell, 0o755)

def run(modes):
    """The helper's keys, in its order, and the bytes the shell was sent."""
    kept = f"{scratch}/kept-{len(os.listdir(scratch))}"
    environment = dict(os.environ, SHELL=shell, KEPT=kept, MODES=modes)
    said = subprocess.run([helper], capture_output=True, text=True, timeout=20, env=environment).stdout.split("\n")
    with open(kept, "rb") as sent:
        return [bytes.fromhex(line) for line in said[:-1]], sent.read()

left, ctrl_left, enter, ctrl_enter, shift_enter, shift_tab, backspace, delete = range(8)

keys, sent = run("")
check(keys[left] == b"\x1b[D" and keys[ctrl_left] == b"\x1b[1;5D", "plain: ctrl reaches the arrows")
check(keys[enter] == b"\r" and keys[shift_enter] == b"\x1b\r", "plain: shift+return comes as alt+return")
check(keys[ctrl_enter] == b"\x1b[27;5;13~", "plain: ctrl+return is not a bare return")
check(keys[shift_tab] == b"\x1b[Z", "plain: shift+tab is back tab")
check(keys[backspace] == b"\x7f" and keys[delete] == b"\x1b[3~", "plain: backspace and delete differ")
check(sent == b"", "no mouse tracking: the mouse sends nothing")

keys, sent = run("\\033[?1h")
check(keys[left] == b"\x1bOD" and keys[ctrl_left] == b"\x1b[1;5D", "application cursor keys: a bare arrow as ESC O")

keys, sent = run("\\033[>1u")
check(keys[ctrl_enter] == b"\x1b[13;5u" and keys[shift_enter] == b"\x1b[13;2u", "kitty: ctrl and shift with return are their own keys")
check(keys[enter] == b"\r", "kitty: a bare return stays return")

keys, sent = run("\\033[?1002h\\033[?1006h")
check(sent == b"\x1b[<0;3;2M" b"\x1b[<32;4;2M" b"\x1b[<0;4;2m",
      "button tracking: the press, one move a cell and the release; a bare move left out")

sys.exit(1 if headless.failures else 0)
