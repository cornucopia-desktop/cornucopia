#!/usr/bin/env python3
# (hole test-tags-unplug :tags (test post-release-tests) :sev gap) unplugging an output and plugging it back (sway's evacuate and restore) is untested; it needs wlr-randr or an output-management client to turn HEADLESS-2 off and on.
"""Shared tags on two monitors, as sway's workspaces work, and the monitor forms that place
monitors and assign them tags (decision 16), read from oranger.sock.
Usage: test.py oranger/build/oranger. Needs foot."""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

oranger = headless.Oranger(sys.argv[1], outputs=2)
try:
    oranger.read(1)
    facts = oranger.facts
    shown = sorted(topic for topic, payload in facts.items() if topic.startswith("tag/") and payload == "state=focused")
    check(shown in (["tag/HEADLESS-1/1", "tag/HEADLESS-2/2"], ["tag/HEADLESS-1/2", "tag/HEADLESS-2/1"]),
          "each monitor starts on its own tag")
    # which monitor took which tag is wlroots' order of announcing them
    first = facts["focus"].split("=")[1]
    second = "HEADLESS-2" if first == "HEADLESS-1" else "HEADLESS-1"
    first_tag = 1 if f"tag/{first}/1" in facts else 2
    second_tag = 3 - first_tag

    oranger.publish("oranger/tag", f"tag={second_tag}")
    check(oranger.wait_for({"focus": f"mon={second}", f"tag/{second}/{second_tag}": "state=focused"},
                           gone=[f"tag/{first}/{second_tag}"]),
          "a tag shown on another monitor takes the focus there, and stays shown on that one monitor")

    oranger.start(["foot", "--app-id=probe", "--title=probe", "sleep", "1000"])
    check(oranger.wait_for({f"tag/{second}/{second_tag}": "state=focused,occupied", f"title/{second}": "text=probe"}),
          "a new window opens on the focused monitor's tag")
    check(oranger.wait_for({"client/1": f"monitor={second}\ttag={second_tag}\tposition=0\tapp=probe"}),
          "each window is a client fact naming its monitor, tag and app, which the bar's tag icons read")
    os.killpg(oranger.processes[-1].pid, 15)
    oranger.wait_for({}, gone=["client/1"])
    # foot sets its app id anew on OSC 176
    oranger.start(["foot", "--app-id=probe", "--title=probe", "sh", "-c", "sleep 1; printf '\\033]176;swapped\\007'; sleep 1000"])
    before = oranger.wait_for({"client/2": f"monitor={second}\ttag={second_tag}\tposition=0\tapp=probe"})
    check(before and oranger.wait_for({"client/2": f"monitor={second}\ttag={second_tag}\tposition=0\tapp=swapped"}),
          "a window that changes its app id while open is reported under the new one")

    oranger.publish("oranger/tag", "tag=3")
    check(oranger.wait_for({"focus": f"mon={second}", f"tag/{second}/3": "state=focused",
                            f"tag/{second}/{second_tag}": "state=occupied"}),
          "a free tag opens on the focused monitor, and the tag left behind keeps living there")

    oranger.publish("oranger/tag", f"tag={first_tag}")
    check(oranger.wait_for({"focus": f"mon={first}"}), "switching to a tag on the other monitor moves the focus")

    oranger.publish("oranger/tag", f"tag={second_tag}")
    check(oranger.wait_for({"focus": f"mon={second}", f"tag/{second}/{second_tag}": "state=focused,occupied"},
                           gone=[f"tag/{first}/{second_tag}"]),
          "a hidden tag with windows is shown on the monitor it lives on, not pulled to the focused one")

    os.killpg(oranger.processes[-1].pid, 15)
    check(oranger.wait_for({}, gone=["client/2"]), "a closed window's client fact is deleted")
finally:
    oranger.stop()


def shows(monitor, tag):
    return {f"tag/{monitor}/{tag}": "state=focused"}


# each placement in turn, so one of them goes against the order wlroots announces them in
for left, right in [("HEADLESS-1", "HEADLESS-2"), ("HEADLESS-2", "HEADLESS-1")]:
    oranger = headless.Oranger(sys.argv[1], outputs=2, config=f'(monitor :match "{left}" :x 0 :y 0 :mode "800x600")\n'
                                                           f'(monitor :match "{right}" :x 800 :y 0 :mode "800x600")\n')
    try:
        check(oranger.wait_for({**shows(left, 1), **shows(right, 2)}),
              f"with no :tags, the monitors at start take tags 1, 2, ... left to right ({left} on the left)")
    finally:
        oranger.stop()

# the exact form comes first and still overrides the wildcard one after it
oranger = headless.Oranger(sys.argv[1], outputs=2, config='(monitor :match "HEADLESS-2" :tags (1 4))\n'
                                                       '(monitor :match "HEADLESS-*" :tags (5))\n')
try:
    check(oranger.wait_for({**shows("HEADLESS-2", 1), **shows("HEADLESS-1", 5)}),
          "a monitor shows the lowest of its :tags; * matches; a form without * overrides one with it")
    oranger.publish("oranger/tag", "tag=5")
    check(oranger.wait_for({"focus": "mon=HEADLESS-1"}), "a tag shown on a monitor focuses that monitor")
    oranger.publish("oranger/tag", "tag=4")
    check(oranger.wait_for({"focus": "mon=HEADLESS-2", **shows("HEADLESS-2", 4)}),
          "a free tag in a monitor's :tags opens on that monitor, not on the focused one")
    oranger.publish("oranger/tag", "tag=2")
    check(oranger.wait_for({"focus": "mon=HEADLESS-2", **shows("HEADLESS-2", 2)}),
          "a free tag no monitor is assigned opens on the focused monitor")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
