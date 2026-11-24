#!/usr/bin/env python3
"""The trays take their width beside the tab row and the windows, and (:tray SIDE) hides and
shows them on the focused monitor or on all (decision 10), seen through tab clicks.
Usage: test.py oranger/build/oranger. Needs foot."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

# monitors made 1920 wide, trays 0.125 each: shown, the tab row is 240 to 1680 and two tabs split at 960;
# with the left one hidden it is 0 to 1680, split at 840; with the right one hidden, 240 to 1920, split at 1080
point = headless.pointer_helper()


def shows(oranger, monitor, text):
    return oranger.wait_for({f"title/{monitor}": f"text={text}"})


def open_tabs(oranger, monitor, names):
    for name in names:
        oranger.start(["foot", f"--title={name}", "sleep", "1000"])
        check(shows(oranger, monitor, name), f"a new tab ({name}) takes the focus")


def toggle(oranger, side):
    oranger.publish("oranger/tray", f"side={side}")
    oranger.read(0.5)


oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    open_tabs(oranger, "HEADLESS-1", ["one", "two"])
    oranger.point(point, 900, 10, "click")
    check(shows(oranger, "HEADLESS-1", "one"), "the tab row starts where the left tray ends")

    toggle(oranger, "left")
    oranger.point(point, 900, 10, "click")
    check(shows(oranger, "HEADLESS-1", "two"), "a hidden left tray gives its width to the tab row")

    toggle(oranger, "left")
    oranger.point(point, 900, 10, "click")
    check(shows(oranger, "HEADLESS-1", "one"), "the left tray shown again takes its width back")

    oranger.point(point, 1000, 10, "click")
    check(shows(oranger, "HEADLESS-1", "two"), "both trays shown, the tab row splits at 960")
    toggle(oranger, "right")
    oranger.point(point, 1000, 10, "click")
    check(shows(oranger, "HEADLESS-1", "one"), "a hidden right tray gives its width to the tab row")
finally:
    oranger.stop()

monitors = """
(monitor :match "HEADLESS-1" :mode "1920x1080" :x 0 :y 0 :tags (1))
(monitor :match "HEADLESS-2" :mode "1920x1080" :x 1920 :y 0 :tags (2))
"""


def two_monitors(scope):
    """tabs one, two on HEADLESS-1 and three, four on HEADLESS-2, then the focus on HEADLESS-1"""
    oranger = headless.Oranger(sys.argv[1], outputs=2, config=monitors + f"(tray :toggle {scope})\n")
    oranger.read(1)
    oranger.publish("oranger/tag", "tag=1")
    open_tabs(oranger, "HEADLESS-1", ["one", "two"])
    oranger.publish("oranger/tag", "tag=2")
    open_tabs(oranger, "HEADLESS-2", ["three", "four"])
    oranger.point(point, 1920 + 300, 10, "click")
    check(shows(oranger, "HEADLESS-2", "three"), "a click on the second monitor's tab row selects its tab")
    oranger.publish("oranger/tag", "tag=1")
    check(oranger.wait_for({"focus": "mon=HEADLESS-1"}), "the focus goes back to the first monitor")
    return oranger


oranger = two_monitors("focused")
try:
    toggle(oranger, "left")
    oranger.point(point, 1920 + 1500, 10, "click")
    check(shows(oranger, "HEADLESS-2", "four"), "a click on the second monitor's other tab selects it")
    oranger.point(point, 1920 + 900, 10, "click")
    check(shows(oranger, "HEADLESS-2", "three"), "with :toggle focused, the other monitor keeps its left tray")
finally:
    oranger.stop()

oranger = two_monitors("all")
try:
    toggle(oranger, "left")
    oranger.point(point, 1920 + 900, 10, "click")
    check(shows(oranger, "HEADLESS-2", "four"), "with :toggle all, the other monitor's left tray hides too")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
