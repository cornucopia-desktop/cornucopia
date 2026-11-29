#!/usr/bin/env python3
"""The trays take their width beside the tab row and the windows, and (:tray SIDE) hides and
shows them on the focused monitor or on all, seen through tab clicks; tray items push each other
apart, their places are kept in the state files, a click opens one and a drag moves it, drags
come in from other apps and go out to them and to the other tray, a left drag moving and a right
one copying, and a path item follows its file renamed in its folder and leaves when it is moved
elsewhere or deleted (decision 10).
Usage: test.py oranger/build/oranger. Needs foot and Python GTK 4."""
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


def until(path, wanted, timeout=12):
    """the items once oranger has written ones that are wanted; else the last it wrote, or []. Oranger
    writes each time the push settles, which a slow drag does more than once, so a file that holds
    still for a while is no answer."""
    deadline = time.time() + timeout
    now = None
    while time.time() < deadline:
        now = items(path)
        if now is not None and wanted(now):
            return now
        time.sleep(0.2)
    print("     the file holds:", now)
    return now or []


# headless monitors give no size, so an item is two cells wide (40 pixels at :cells 20) and its
# box twice that across, by its icon and a label cell high: in a 240 by 1080 tray, 1/3 across
# and 60/1080 down
across, down = 80 / 240, 60 / 1080


def apart(placed):
    return all(abs(first[1] - second[1]) >= across - 0.01 or abs(first[2] - second[2]) >= down - 0.01
               for index, first in enumerate(placed) for second in placed[index + 1:])

oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    folder = oranger.scratch + "/state/oranger"
    left, right = folder + "/tray-left.conf", folder + "/tray-right.conf"
    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0.5 :y 0.5)\n'
                   '(item :uri "file:///home/b%20c.png" :x 0.5 :y 0.5)\n'
                   '(item :uri "https://example.com/page")\n')
    placed = until(left, lambda now: len(now) == 3 and apart(now))
    check(len(placed) == 3, "oranger reads a tray file written while it runs and writes the places back")
    check([uri for uri, _, _ in placed] == ["file:///home/a.pdf", "file:///home/b%20c.png", "https://example.com/page"],
          "the items keep their URIs and their order")
    check(apart(placed), "items at one place, or with none, are pushed apart until none overlap")
    check(all(across / 2 - 0.01 <= x <= 1 - across / 2 + 0.01 and down / 2 - 0.01 <= y <= 1 - down / 2 + 0.01
              for _, x, y in placed), "every item stays inside its tray")
    check(items(right) is None, "the right tray's file is a list of its own, untouched")

    with open(right, "w") as file:
        file.write('(item :uri "file:///home/d.txt" :x 0.05 :y 0.75)\n')
    alone = [("file:///home/d.txt", round(across / 2, 4), 0.75)]
    check(until(right, lambda now: now == alone) == alone and items(left) == placed,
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
    inside = [("file:///home/a.pdf", round(across / 2, 4), 0.5)]
    check(until(left, lambda now: now == inside) == inside, "an item off the tray's edge is pushed inside")
    # its middle: 1/6 of 240 across, half of 1080 down
    oranger.point(point, 40, 540, "click")
    check(opened_now() == ["file:///home/a.pdf"], "a click on an item opens its URI with xdg-open")

    oranger.point(point, 40, 540, "drag", 120, 900)
    moved = until(left, lambda now: len(now) == 1 and abs(now[0][1] - 0.5) < 0.01 and abs(now[0][2] - 900 / 1080) < 0.01)
    check(len(moved) == 1 and abs(moved[0][1] - 0.5) < 0.01 and abs(moved[0][2] - 900 / 1080) < 0.01,
          "a drag moves the item to where it is let go, and the place is kept")
    check(opened_now(timeout=0.5) == ["file:///home/a.pdf"], "a drag opens nothing")

    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0.5 :y 0.3)\n(item :uri "file:///home/b.pdf" :x 0.5 :y 0.7)\n')
    oranger.read(1)
    oranger.point(point, 120, 324, "drag", 120, 756)
    def dropped_on(now):
        return len(now) == 2 and abs(now[0][1] - 0.5) < 0.01 and abs(now[0][2] - 0.7) < 0.01 and apart(now)
    check(dropped_on(until(left, dropped_on)),
          "an item dragged onto another stays where it is let go, and pushes the other away")

    # a, held at 0.7 down, is in the middle at 756
    oranger.point(point, 120, 756, "right")
    time.sleep(0.6)
    oranger.point(point, 120, 756, "right")
    oranger.read(1)
    check(len(items(left)) == 2, "two right clicks on an item further apart than a double click remove nothing")
    oranger.point(point, 120, 756, "right")
    oranger.point(point, 120, 756, "right")
    check([uri for uri, _, _ in until(left, lambda now: len(now) == 1)] == ["file:///home/b.pdf"],
          "a double right click on an item removes it, and the file keeps the rest")

    # a drag from another app, let go over the left tray at 120 across, 1/4 down
    oranger.environment.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo")
    oranger.start([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "dragsource.py"),
                   "file:///home/c%20d.txt", "https://example.com/e"])
    check(oranger.wait_for({"title/HEADLESS-1": "text=source"}), "the drag source opens")
    oranger.point(point, 960, 540, "drag", 120, 270)
    dropped = until(left, lambda now: len(now) == 3)
    check(sorted(uri for uri, _, _ in dropped) == ["file:///home/b.pdf", "file:///home/c%20d.txt", "https://example.com/e"],
          "URIs dragged from another app and let go over a tray become its items")
    check(all(abs(y - 0.25) < 0.15 for uri, _, y in dropped if uri != "file:///home/b.pdf"),
          "dropped items land where they were let go, pushed apart")

    # a browser's image: the page's URL, and the image itself as image/png
    image = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../vendor/stb/data/easy_font_raw.png")
    oranger.start([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "dragsource.py"),
                   "--png", image, "https://example.com/page/photo/1"])
    check(oranger.wait_for({"title/HEADLESS-1": "text=image source"}), "the image drag source opens")
    oranger.point(point, 960, 540, "drag", 120, 810)
    taken = [uri for uri, _, _ in until(left, lambda now: len(now) == 4) if uri not in [uri for uri, _, _ in dropped]]
    saved = taken[0][len("file://"):] if len(taken) == 1 and taken[0].startswith("file://") else None
    check(saved is not None and saved.startswith(oranger.scratch + "/runtime/oranger/drops/")
          and open(saved, "rb").read() == open(image, "rb").read(),
          "a remote URI dragged with an image is taken as that image, saved under the runtime folder")
finally:
    oranger.stop()

# out: the left tray at 0 to 240 across, the right at 1680 to 1920, a window between
oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    folder = oranger.scratch + "/state/oranger"
    left, right = folder + "/tray-left.conf", folder + "/tray-right.conf"
    a_file, b_file = oranger.scratch + "/a.pdf", oranger.scratch + "/b.pdf"
    a_uri, b_uri = "file://" + a_file, "file://" + b_file
    open(a_file, "w").close()
    open(b_file, "w").close()
    with open(left, "w") as file:
        file.write(f'(item :uri "{a_uri}" :x 0.5 :y 0.5)\n(item :uri "{b_uri}" :x 0.5 :y 0.8)\n')
    oranger.read(1)
    received = oranger.scratch + "/received"
    oranger.environment.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo")
    oranger.start([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "droptarget.py"), received])
    check(oranger.wait_for({"title/HEADLESS-1": "text=target"}), "the drop target opens")

    def uris(path, wanted):
        return [uri for uri, _, _ in until(path, lambda now: [uri for uri, _, _ in now] == wanted)]

    def got(timeout=5):
        deadline = time.time() + timeout
        while time.time() < deadline and not os.path.exists(received):
            time.sleep(0.1)
        time.sleep(0.3)
        return open(received).read().split() if os.path.exists(received) else []

    # a right drag, which leaves the tray at once and so leaves the item where it is
    oranger.point(point, 120, 540, "right-drag", 960, 10)
    oranger.read(1)
    check(not os.path.exists(received) and not os.path.exists(right),
          "a drag let go over nothing, the tab row, changes nothing")
    oranger.point(point, 120, 540, "drag", 1800, 540)
    check(uris(right, [a_uri]) == [a_uri] and uris(left, [b_uri]) == [b_uri],
          "a left drag from one tray to the other moves the item there")
    oranger.point(point, 1800, 540, "right-drag", 120, 540)
    check(uris(left, [b_uri, a_uri]) == [b_uri, a_uri]
          and uris(right, [a_uri]) == [a_uri],
          "a right drag puts a copy in the other tray, and the item stays")

    oranger.point(point, 1800, 540, "right-drag", 960, 540)
    check(got() == [a_uri], "a right drag out to an app hands it the item's URI")
    check(uris(right, [a_uri]) == [a_uri], "and the item stays")
    os.remove(received)
    oranger.point(point, 1800, 540, "drag", 960, 540)
    check(got() == [a_uri], "a left drag out to an app that takes the move hands it the URI")
    oranger.read(1)
    check([uri for uri, _, _ in items(right)] == [a_uri], "and the item stays, as the app left its file")
    renamed = "file://" + oranger.scratch + "/a%20renamed.pdf"
    os.rename(a_file, oranger.scratch + "/a renamed.pdf")
    check(uris(right, [renamed]) == [renamed] and uris(left, [b_uri, renamed]) == [b_uri, renamed],
          "a path item follows its file renamed in its folder, in both trays")
    os.mkdir(oranger.scratch + "/elsewhere")
    os.rename(oranger.scratch + "/a renamed.pdf", oranger.scratch + "/elsewhere/a.pdf")
    check(uris(right, []) == [] and uris(left, [b_uri]) == [b_uri],
          "a path item leaves, from both trays, when its file is moved to another folder")
    os.remove(b_file)
    check(uris(left, []) == [], "and when its file is deleted")

    os.remove(received)
    with open(right, "w") as file:
        file.write('(item :uri "https://example.com/e" :x 0.5 :y 0.5)\n')
    oranger.read(1)
    oranger.point(point, 1800, 540, "drag", 960, 540)
    check(got() == ["https://example.com/e"], "a left drag of a link out to an app hands it the URI")
    check(uris(right, []) == [], "and the link leaves its tray, as it has no file to leave with")
finally:
    oranger.stop()

# a URI's broken percent escape, at its end, stays as typed: the item still names its file
oranger = headless.Oranger(sys.argv[1], outputs=1, config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n')
try:
    oranger.read(1)
    left = oranger.scratch + "/state/oranger/tray-left.conf"
    for name in ("c%a", "d%"):
        open(oranger.scratch + "/" + name, "w").close()
    with open(left, "w") as file:
        file.write(f'(item :uri "file://{oranger.scratch}/c%a" :x 0.5 :y 0.3)\n'
                   f'(item :uri "file://{oranger.scratch}/d%" :x 0.5 :y 0.7)\n')
    oranger.read(1)
    os.rename(oranger.scratch + "/c%a", oranger.scratch + "/c renamed")
    os.rename(oranger.scratch + "/d%", oranger.scratch + "/d renamed")
    wanted = sorted(f"file://{oranger.scratch}/{name}%20renamed" for name in "cd")
    check(sorted(uri for uri, _, _ in until(left, lambda now: sorted(uri for uri, _, _ in now) == wanted)) == wanted,
          "an item whose URI ends in a broken percent escape follows its file, the escape taken as typed")
finally:
    oranger.stop()

os.remove(opened)
oranger = headless.Oranger(sys.argv[1], outputs=1,
                           config='(monitor :match "HEADLESS-1" :mode "1920x1080")\n(tray :click request)\n')
try:
    oranger.read(1)
    left = oranger.scratch + "/state/oranger/tray-left.conf"
    with open(left, "w") as file:
        file.write('(item :uri "file:///home/a.pdf" :x 0 :y 0.5)\n')
    until(left, lambda now: len(now) == 1)
    oranger.point(point, 40, 540, "click")
    oranger.read(1)
    check(["tray/open", "uri=file:///home/a.pdf", "side=left"] in oranger.events,
          "with (tray :click request), a click publishes tray/open on the socket")
    check(opened_now(timeout=0.5) == [], "and runs no xdg-open")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
