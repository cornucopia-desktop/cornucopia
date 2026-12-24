#!/usr/bin/env python3
"""Stay awake: while it is on, the session's idle lock does not start; once off, it does.
Usage: test.py oranger/build/oranger. Needs swayidle."""
import os, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

oranger = headless.Oranger(sys.argv[1], outputs=1)
idled = oranger.scratch + "/idled"
try:
    check(oranger.wait_for({"stayawake": "state=off"}), "stay awake starts off")
    oranger.publish("oranger/stayawake", "action=toggle")
    check(oranger.wait_for({"stayawake": "state=on"}), "a toggle, as the bar's button sends, turns it on")
    oranger.start(["swayidle", "-w", "timeout", "1", f"touch {idled}"])
    time.sleep(3)
    check(not os.path.exists(idled), "while it is on, swayidle's timeout does not run")
    oranger.publish("oranger/stayawake", "action=off")
    time.sleep(3)
    check(os.path.exists(idled), "once it is off, swayidle's timeout runs again")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
