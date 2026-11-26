#!/usr/bin/env python3
"""An sc2 popup (an on-demand layer) has the keyboard from when it opens. The pointer passing over a
window leaves it there; a click on a window takes it, and a click on the popup gives it back. A popup lies
over the tray, and a click there reaches it. One that asks to close on losing the keyboard closes, on a
click on a window or on a part of the tray it does not cover.
Usage: test.py oranger/build/oranger. Needs foot, wtype, vendor/sc2 built and a GPU."""
import os, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

sc2 = os.path.join(here, "..", "..", "vendor", "sc2")
sc2host = os.path.join(sc2, "build", "sc2host")
popup = os.path.join(tempfile.mkdtemp(), "popup")
subprocess.run(["cc", "-std=c99", "-Wall", "-Wextra", "-I", os.path.join(sc2, "include"), os.path.join(here, "popup.c"),
                os.path.join(sc2, "build", "libsc2.a"), "-o", popup], check=True)
point = headless.pointer_helper()


def popup_has(typed, lines, timeout=3):
    """True once the popup's file holds these lines, in order and nothing else."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(typed) and open(typed).read().split() == lines:
            return True
        time.sleep(0.1)
    print("     the popup has:", open(typed).read().split() if os.path.exists(typed) else None)
    return False


def closes(process):
    try:
        process.wait(timeout=3)
        return True
    except subprocess.TimeoutExpired:
        return False


oranger = headless.Oranger(sys.argv[1], outputs=1, renderer="gles2")
try:
    oranger.read(1)
    oranger.start(["foot", "--title=one", "sleep", "1000"])
    check(oranger.wait_for({"title/HEADLESS-1": "text=one"}), "a window opens with the focus")
    typed = popup + ".typed"
    oranger.start([sc2host, popup, typed])
    oranger.read(2)

    oranger.type("a")
    check(popup_has(typed, ["a"]), "a popup takes the keyboard when it opens")
    oranger.point(point, 960, 540)
    oranger.type("b")
    check(popup_has(typed, ["a", "b"]), "the pointer passing over a window leaves the keyboard with the popup")
    # the popup is 200 by 80 at the top right, under the 20 pixel tab row, over the right tray (from 1120 of 1280)
    oranger.point(point, 1900, 90, "click")
    check(popup_has(typed, ["a", "b", "click"]), "a click on the popup over the tray reaches the popup")
    oranger.point(point, 960, 540, "click")
    oranger.type("c")
    check(popup_has(typed, ["a", "b", "click"], timeout=1), "a click on a window takes the keyboard from the popup")
    oranger.point(point, 1900, 90, "click")
    oranger.type("d")
    check(popup_has(typed, ["a", "b", "click", "click", "d"]), "a click on the popup gives it the keyboard back")
    oranger.processes[-1].kill()

    typed = popup + ".closing"
    oranger.start([sc2host, popup, typed, "close-on-leave"])
    oranger.read(2)
    oranger.type("e")
    check(popup_has(typed, ["e"]), "a popup that closes on losing the keyboard takes it when it opens")
    oranger.point(point, 960, 540, "click")
    check(closes(oranger.processes[-1]), "a click on a window closes a popup that asked to close on losing the keyboard")

    oranger.start([sc2host, popup, popup + ".tray", "close-on-leave"])
    oranger.read(2)
    oranger.point(point, 1800, 600, "click")
    check(closes(oranger.processes[-1]), "a click on the tray, where no surface is, closes it too")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
