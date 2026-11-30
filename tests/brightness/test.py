#!/usr/bin/env python3
"""Brightness and night light across oranger, kippsrv and cornucopia's brightness source (decision 26): a
monitor with no backlight is dimmed by oranger, whether the request comes to kippsrv or from
oranger's own key. Usage: test.py oranger/build/oranger. Needs wtype. Runs kippsrv's release from
vendor/kippsrv in oranger's scratch home, never the machine's own."""
import os, shutil, socket, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

oranger = headless.Oranger(sys.argv[1], 1)
runtime = oranger.environment["XDG_RUNTIME_DIR"]
sources = oranger.scratch + "/share/kippsrv/sources.d"
os.makedirs(sources)
shutil.copy(f"{repository}/oranger/src/wm-oranger.lua", sources)
shutil.copy(f"{repository}/session/brightness-cornucopia.lua", sources)
oranger.environment.update(XDG_DATA_DIRS=oranger.scratch + "/share", XDG_DATA_HOME=oranger.scratch + "/data",
                           PATH=f"{repository}/session:{os.environ['PATH']}")


def online():
    """True once kippsrv runs the oranger and brightness sources."""
    try:
        with open(f"{runtime}/kippsrv.state") as file:
            state = file.read()
    except FileNotFoundError:
        return False
    return all(f"status/{name}\tstate=online" in state for name in ("oranger", "brightness"))


def request(topic, *fields):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.connect(f"{runtime}/kippsrv.sock")
        connection.sendall(("connect\tfeeder\n" + "\t".join(["publish", topic, *fields]) + "\n").encode())
        time.sleep(0.2)


try:
    oranger.start([f"{repository}/vendor/kippsrv/bin/kippsrv"])
    for _ in range(60):
        if online():
            break
        time.sleep(0.1)
    check(online(), "kippsrv runs cornucopia's brightness source beside oranger's")
    check(oranger.wait_for({"dim/HEADLESS-1": "percent=100", "nightlight": "state=off"}),
          "a monitor starts undimmed, night light off")

    request("brightness/request", "monitor=HEADLESS-1", "action=set", "percent=40")
    check(oranger.wait_for({"dim/HEADLESS-1": "percent=40"}),
          "a set for a monitor with no backlight reaches oranger as a dim, through kippsrv")
    request("brightness/request", "monitor=HEADLESS-1", "action=step", "by=-5")
    check(oranger.wait_for({"dim/HEADLESS-1": "percent=35"}), "a step does too")

    oranger.type("-k", "XF86MonBrightnessUp")
    check(oranger.wait_for({"dim/HEADLESS-1": "percent=40"}),
          "the brightness key goes from oranger through kippsrv and back to oranger")

    request("oranger/nightlight", "action=toggle")
    check(oranger.wait_for({"nightlight": "state=on"}), "night light turns on through kippsrv, as the bar asks")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
