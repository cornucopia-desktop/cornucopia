#!/usr/bin/env python3
"""The battery fact, from upower's answer: a laptop has one, with a whole percent and a state, and a
machine with no battery has none, so the bar shows nothing. upower is a stand-in printing a recorded
answer. Usage: test.py [KIPPSRV], vendor/kippsrv's when none. Runs in a scratch home."""
import os, shutil, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
program = sys.argv[1] if len(sys.argv) > 1 else f"{repository}/vendor/kippsrv/bin/kippsrv"

LAPTOP = """  power supply:         yes
  updated:              Thu 24 Dec 2026 01:09:11 AM UTC (18 seconds ago)
  has history:          no
  battery
    present:             yes
    state:               discharging
    energy:              22.45 Wh
    time to empty:       3.9 hours
    percentage:          53.6%
    icon-name:          'battery-good-symbolic'
"""
DESKTOP = """  power supply:         no
  updated:              Thu 24 Dec 2026 01:09:11 AM UTC (18 seconds ago)
  unknown
    warning-level:       none
    percentage:          0%
    icon-name:          'battery-missing-symbolic'
"""


def battery(answer):
    """The battery fact's fields once kippsrv has read upower; None for no fact."""
    scratch = tempfile.mkdtemp()
    sources = scratch + "/data/kippsrv/sources.d"
    for folder in ("/runtime", "/config", "/programs", "/data/kippsrv/sources.d"):
        os.makedirs(scratch + folder, 0o700)
    shutil.copy(f"{repository}/session/battery-cornucopia.lua", sources)
    with open(scratch + "/answer", "w") as file:
        file.write(answer)
    with open(scratch + "/programs/upower", "w") as file:
        file.write(f'#!/bin/sh\ncat "{scratch}/answer"\ntouch "{scratch}/asked"\n')
    os.chmod(scratch + "/programs/upower", 0o755)
    environment = {key: value for key, value in os.environ.items() if key != "DBUS_SESSION_BUS_ADDRESS"}
    environment.update(HOME=scratch, XDG_RUNTIME_DIR=scratch + "/runtime", XDG_CONFIG_HOME=scratch + "/config",
                       XDG_DATA_HOME=scratch + "/data", XDG_DATA_DIRS=scratch + "/share",
                       PATH=f"{scratch}/programs:{os.environ['PATH']}")
    kippsrv = subprocess.Popen([program], env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        for _ in range(50):
            if os.path.exists(scratch + "/asked"):
                break
            time.sleep(0.1)
        check(os.path.exists(scratch + "/asked"), "kippsrv asks upower")
        time.sleep(0.5)
        with open(scratch + "/runtime/kippsrv.state") as file:
            lines = [line.rstrip("\n").split("\t") for line in file]
        return next((dict(field.split("=", 1) for field in line[2:]) for line in lines if line[1:2] == ["battery"]), None)
    finally:
        os.killpg(kippsrv.pid, signal.SIGTERM)
        kippsrv.wait()
        shutil.rmtree(scratch, ignore_errors=True)


check(battery(LAPTOP) == {"percent": "54", "state": "discharging"}, "a laptop's battery fact holds its percent and state")
check(battery(DESKTOP) is None, "a machine with no battery has no battery fact")

sys.exit(1 if headless.failures else 0)
