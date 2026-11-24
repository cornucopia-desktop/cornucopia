#!/usr/bin/env python3
"""Windows are tabs and children (decision 9), with parents from xdg-foreign too, read from oranger.sock.
Usage: test.py oranger/build/oranger. Needs foot and Python GTK 4."""
import os, sys

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

oranger = headless.Oranger(sys.argv[1], outputs=1)
oranger.environment.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo")
title = "title/HEADLESS-1"


def shows(text):
    return oranger.wait_for({title: f"text={text}"})


try:
    oranger.read(1)
    for name in ["one", "two"]:
        oranger.start(["foot", f"--title={name}", "sleep", "1000"])
        check(shows(name), f"a new tab ({name}) takes the focus")
    oranger.start([sys.executable, os.path.join(here, "family.py")])
    check(shows("child"), "a child opens with the focus")

    oranger.publish("oranger/tab", "tab=-1")
    check(shows("two"), "tab -1 goes to the tab before")
    oranger.publish("oranger/tab", "tab=+1")
    check(shows("child"), "coming back to a tab focuses the window focused last in it, the child")
    oranger.publish("oranger/tab", "tab=+1")
    check(shows("one"), "tab +1 wraps from the last tab to the first")

    oranger.publish("oranger/tab", "tab=3")
    check(shows("child"), "tab=3 is the third tab; a child is not a tab of its own")
    oranger.publish("oranger/move", "tab=1")
    oranger.publish("oranger/tab", "tab=2")
    check(shows("one"), "move tab=1 puts the focused tab first and the others after it")
    oranger.publish("oranger/tab", "tab=1")
    check(shows("child"), "the moved tab keeps its child")

    oranger.publish("oranger/close")
    check(shows("three"), "closing a child gives the focus to its parent, not to another tab")

    oranger.start([sys.executable, os.path.join(here, "foreign.py")])
    check(shows("portal"), "a dialog whose parent is in another process (xdg-foreign) opens with the focus")
    oranger.publish("oranger/tab", "tab=-1")
    check(shows("two"), "tab -1 from that dialog skips its parent's tab: the dialog is a child of the window that asked")

    oranger.processes[-1].kill()  # four's process only; the dialog's process stays
    oranger.publish("oranger/tab", "tab=4")
    check(shows("portal"), "when the window that asked closes, its dialog stays, as a tab of its own")
finally:
    oranger.stop()

# the tab row is the top cell, 20 pixels at the built-in :cells; tabs share its width
point = headless.pointer_helper()
oranger = headless.Oranger(sys.argv[1], outputs=1)
oranger.environment.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo")
try:
    oranger.read(1)
    for name in ["one", "two"]:
        oranger.start(["foot", f"--title={name}", "sleep", "1000"])
        check(shows(name), f"a new tab ({name}) takes the focus")
    oranger.point(point, 400, 10)
    oranger.point(point, 400, 10, "click")
    clicked = shows("one")
    check(clicked, "the pointer over the tab row is harmless, and a click on a tab selects it")
    oranger.point(point, 400, 10, "wheel")
    check(clicked and shows("two"), "a wheel notch down over the tab row goes to the next tab")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
