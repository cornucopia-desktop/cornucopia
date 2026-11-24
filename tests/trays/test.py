#!/usr/bin/env python3
"""The trays take their width beside the tab row and the windows, and (:tray SIDE) hides and
shows them on the focused monitor or on all, seen through tab clicks; tray items push each other
apart, their places are kept in the state files, a click opens one and a drag moves it (decision 10).
Usage: test.py oranger/build/oranger. Needs foot."""
import os, re, sys, tempfile, time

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


def items(path):
    """(uri, x, y) for each item in a tray file, or None while oranger has not written it"""
    try:
        text = open(path).read()
    except FileNotFoundError:
        return None
    if not text.startswith("; oranger's"):
        return None
    return [(uri, float(x), float(y)) for uri, x, y in re.findall(r'\(item :uri "([^"]*)" :x ([0-9.]+) :y ([0-9.]+)\)', text)]


def written(path, count, timeout=12):
    """the items once oranger has written count of them and they stay put"""
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        now = items(path)
        if now is not None and len(now) == count and now == last:
            return now
        last = now
        time.sleep(0.5)
    print("     the file holds:", last)
    return None


# headless monitors give no size, so an item is two cells wide (40 pixels at :cells 20) and its
# box twice that across, by its icon and a label cell high: in a 240 by 1080 tray, 1/3 across
# and 60/1080 down
across, down = 80 / 240, 60 / 1080
oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    folder = oranger.scratch + "/state/oranger"
    left, right = folder + "/tray-left.conf", folder + "/tray-right.conf"
    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0.5 :y 0.5)\n'
                   '(item :uri "file:///home/b%20c.png" :x 0.5 :y 0.5)\n'
                   '(item :uri "https://example.com/page")\n')
    placed = written(left, 3)
    check(placed is not None, "oranger reads a tray file written while it runs and writes the places back")
    placed = placed or []
    check([uri for uri, _, _ in placed] == ["file:///home/a.pdf", "file:///home/b%20c.png", "https://example.com/page"],
          "the items keep their URIs and their order")
    apart = all(abs(first[1] - second[1]) >= across - 0.01 or abs(first[2] - second[2]) >= down - 0.01
                for index, first in enumerate(placed) for second in placed[index + 1:])
    check(apart, "items at one place, or with none, are pushed apart until none overlap")
    check(all(across / 2 - 0.01 <= x <= 1 - across / 2 + 0.01 and down / 2 - 0.01 <= y <= 1 - down / 2 + 0.01
              for _, x, y in placed), "every item stays inside its tray")
    check(items(right) is None, "the right tray's file is a list of its own, untouched")

    with open(right, "w") as file:
        file.write('(item :uri "file:///home/d.txt" :x 0.05 :y 0.75)\n')
    check(written(right, 1) == [("file:///home/d.txt", round(across / 2, 4), 0.75)] and written(left, 3) == placed,
          "an item alone is kept where it is, pushed only off the tray's edge, and the other side stays as it was")
finally:
    oranger.stop()

# a click runs xdg-open: this one writes down what it was given
fake = tempfile.mkdtemp()
opened = fake + "/opened"
with open(fake + "/xdg-open", "w") as file:
    file.write(f'#!/bin/sh\necho "$@" >> {opened}\n')
os.chmod(fake + "/xdg-open", 0o755)
os.environ["PATH"] = fake + ":" + os.environ["PATH"]


def opened_now(timeout=3):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(opened):
            return open(opened).read().split()
        time.sleep(0.1)
    return []


oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    left = oranger.scratch + "/state/oranger/tray-left.conf"
    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0 :y 0.5)\n')
    placed = written(left, 1)
    check(placed == [("file:///home/a.pdf", round(across / 2, 4), 0.5)], "an item off the tray's edge is pushed inside")
    # its middle: 1/6 of 240 across, half of 1080 down
    oranger.point(point, 40, 540, "click")
    check(opened_now() == ["file:///home/a.pdf"], "a click on an item opens its URI with xdg-open")

    oranger.point(point, 40, 540, "drag", 120, 900)
    moved = written(left, 1)
    check(moved is not None and abs(moved[0][1] - 0.5) < 0.01 and abs(moved[0][2] - 900 / 1080) < 0.01,
          "a drag moves the item to where it is let go, and the place is kept")
    check(opened_now(timeout=0.5) == ["file:///home/a.pdf"], "a drag opens nothing")

    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0.5 :y 0.3)\n(item :uri "file:///home/b.pdf" :x 0.5 :y 0.7)\n')
    oranger.read(1)
    oranger.point(point, 120, 324, "drag", 120, 756)
    after = written(left, 2)
    check(after is not None and abs(after[0][1] - 0.5) < 0.01 and abs(after[0][2] - 0.7) < 0.01
          and (abs(after[1][1] - 0.5) >= across - 0.01 or abs(after[1][2] - 0.7) >= down - 0.01),
          "an item dragged onto another stays where it is let go, and pushes the other away")

    # a, held at 0.7 down, is in the middle at 756
    oranger.point(point, 120, 756, "right")
    time.sleep(0.6)
    oranger.point(point, 120, 756, "right")
    oranger.read(1)
    check(len(items(left)) == 2, "two right clicks on an item further apart than a double click remove nothing")
    oranger.point(point, 120, 756, "right")
    oranger.point(point, 120, 756, "right")
    check([uri for uri, _, _ in written(left, 1) or []] == ["file:///home/b.pdf"],
          "a double right click on an item removes it, and the file keeps the rest")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
