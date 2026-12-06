#!/usr/bin/env python3
"""A side that holds an app takes the layer surface of that namespace and sizes it to the side, whatever
it asked; presses on it reach it, (:tray left) hides it, and with the app gone the side stays empty. A
side that holds nothing gives its place to the windows. Bad :holds and :aspect values are said, and
the built-in ones used.
Usage: test.py oranger/build/oranger. Needs foot, vendor/sc2 built and a GPU."""
import os, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

sc2 = os.path.join(here, "..", "..", "vendor", "sc2")
host = os.path.join(sc2, "build", "sc2")
side = os.path.join(tempfile.mkdtemp(), "side")
subprocess.run(["cc", "-std=c99", "-Wall", "-Wextra", "-I", os.path.join(sc2, "include"), os.path.join(here, "side.c"),
                os.path.join(sc2, "build", "libsc2.a"), "-o", side], check=True)
point = headless.pointer_helper()

# 1920 by 1080 under a 20 pixel tab row: a 72:53 window area is 1440 by 1060, so a side is 240, 24
# cells of 10. The right side holds nothing, so the tab row is 240 to 1920 and two tabs split at 1080;
# with the left side hidden too, 0 to 1920, split at 960.
screen = '(monitor :match "HEADLESS-1" :mode "1920x1080")\n(windows :aspect 72:53)\n'


def shows(oranger, text):
    return oranger.wait_for({"title/HEADLESS-1": f"text={text}"})


def side_wrote(path, wanted, timeout=3):
    """True once the side's file ends in these lines."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(path) and open(path).read().split()[-len(wanted):] == wanted:
            return True
        time.sleep(0.1)
    print("     the side wrote:", open(path).read().split() if os.path.exists(path) else None)
    return False


oranger = headless.Oranger(sys.argv[1], outputs=1, renderer="gles2",
                           config=screen + '(left :holds "side-*")\n(right :holds nothing)\n')
try:
    oranger.read(1)
    for name in ("one", "two"):
        oranger.start(["foot", f"--title={name}", "sleep", "1000"])
        check(shows(oranger, name), f"a new tab ({name}) takes the focus")
    written = side + ".written"
    oranger.start([host, side, written, "side-test"])
    check(side_wrote(written, ["24"]), "the app takes the side's width, not the 4 columns it asked")

    oranger.point(point, 1000, 10, "click")
    check(shows(oranger, "one"), "the tab row starts where the app's side ends")
    oranger.point(point, 1150, 10, "click")
    check(shows(oranger, "two"), "a side that holds nothing gives its place to the windows")

    oranger.point(point, 120, 540, "click")
    check(side_wrote(written, ["click"]), "a press on the side reaches the app")

    oranger.publish("oranger/tray", "side=left")
    oranger.read(0.5)
    oranger.point(point, 1000, 10, "click")
    check(shows(oranger, "two"), "a hidden app side gives its width to the tab row")
    oranger.point(point, 120, 540, "click")
    check(side_wrote(written, ["click"]) and open(written).read().split().count("click") == 1,
          "and the hidden app takes no presses")

    oranger.publish("oranger/tray", "side=left")
    oranger.read(0.5)
    oranger.processes[-1].kill()
    oranger.read(1)
    oranger.point(point, 1000, 10, "click")
    check(shows(oranger, "one"), "with the app gone, its side stays, empty")

    said = len(open(oranger.log).read().splitlines())
    bad_holds = ["5", "(tray)", '""', "trays"]
    bad_aspects = ["4:0", "0:3", "-4:3", "4:3x", "4", ":3", "4:", "4.5:3", "\"\""]
    for value in bad_holds:
        oranger.write_config(screen + f"(left :holds {value})\n")
        oranger.read(0.5)
    for value in bad_aspects:
        oranger.write_config(f"(windows :aspect {value})\n")
        oranger.read(0.5)
    lines = open(oranger.log).read().splitlines()[said:]
    check(sum("(left :holds ...) needs tray, nothing, or an app id in quotes" in line for line in lines) == len(bad_holds),
          "each bad :holds is said")
    check(sum("(windows :aspect ...) needs a width and a height above 0" in line for line in lines) == len(bad_aspects),
          "each bad :aspect is said")

    # the built-in 4:3 leaves (1920 - 1060 * 4 / 3) / 2, 253 a side: 25 cells
    oranger.write_config(screen.replace("72:53", "0:1") + '(left :holds "side-*")\n')
    oranger.read(1)
    written = side + ".fallback"
    oranger.start([host, side, written, "side-test"])
    check(side_wrote(written, ["25"]), "with a bad :aspect, the built-in 4:3 sizes the sides")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
