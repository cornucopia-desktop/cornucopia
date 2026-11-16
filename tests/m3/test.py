#!/usr/bin/env python3
"""M3: plumer moves a selection between two sc2 apps. Usage: test.py oranger/build/oranger plumer.
Needs odin and a GPU: sc2host draws with Vulkan, so oranger renders with gles2."""
import os, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import Plumer, check

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
host = os.path.join(root, "vendor", "sc2", "build", "sc2host")
note = os.path.join(tempfile.mkdtemp(), "note")
subprocess.run([os.path.join(root, "libsc2fields", "build.sh")], check=True)
subprocess.run(["odin", "build", os.path.join(root, "tests", "m3", "note"), "-out:" + note], check=True)


def titled(window, title, seconds=3):
    """True once oranger reports window with title."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if any(line[:2] == ["win", window] and f"title={title}" in line for line in oranger.lines()):
            return True
    return False


oranger = headless.Oranger(sys.argv[1], renderer="gles2")
plumer = Plumer(os.path.abspath(sys.argv[2]), oranger.env)
try:
    receiver = oranger.open("note", [host, note, "kept"])
    sender = oranger.open("note", [host, note, "moved words"])
    check(receiver and sender, "an sc2 app's window maps with its app id, so rules can match it")
    plumer.type("$pl_sel | :send #+1 :put\r")
    check(titled(receiver, "moved words"), "$pl_sel | :send #+1 :put moves the text into the other app, which draws it")
    plumer.type("printf '<%s>' #+1$pl_sel\r")
    check(plumer.wait_for("<moved words>"), "the other app publishes what it was sent")
finally:
    plumer.close()
    oranger.close()
sys.exit(headless.failures != 0)
