#!/usr/bin/env python3
# (hole test-tags-unplug :tags test) unplugging an output and plugging it back (sway's evacuate and restore) is untested; it needs wlr-randr or an output-management client to turn HEADLESS-2 off and on.
"""Shared tags on two monitors, as sway's workspaces work, read from oranger.sock.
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
          "each monitor starts on its own tag, the lowest free one in the order they appear")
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
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
