#!/usr/bin/env python3
"""oranger through fig's kippsrv config, as sc2st and figer read it.
Usage: test.py oranger/build/oranger path/to/kippsrv. Needs foot, wtype and vendor/kippsrv."""
import os, subprocess, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIND = 'oranger.bind("SUPER + Return", "Probe", "true")\n'

wm = headless.Oranger(sys.argv[1], config=BIND)
server = None
try:
    with open(f"{repository}/session/service/kippsrv/kippsrv.lua") as file:
        config = file.read()
    config = config.replace("/usr/share/kippsrv/lua", f"{repository}/vendor/kippsrv/lua")
    config = config.replace("$XDG_RUNTIME_DIR/oranger/kipp", wm.path)
    with open(wm.scratch + "/kippsrv.lua", "w") as file:
        file.write(config)
    # Its own bus, so the notify and tray names never touch the running desktop's.
    server = subprocess.Popen(["dbus-run-session", "--", os.path.abspath(sys.argv[2]), wm.scratch + "/kippsrv.lua"],
                              env={key: value for key, value in wm.env.items() if key != "DBUS_SESSION_BUS_ADDRESS"},
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    path = wm.scratch + "/runtime/kippsrv.sock"
    for _ in range(50):
        if os.path.exists(path):
            break
        time.sleep(0.1)
    time.sleep(0.5)
    window = wm.window("probe")

    first = wm.connect(path)
    dump = wm.lines(first)
    check(any(line[:2] == ["win", window] and "app=probe" in line for line in dump),
          "oranger's windows reach kippsrv's readers")

    first.sendall(b"WM_LINE\tref=k1\tstep=:where #\n")
    answer = next((line for line in wm.lines(first) if line[0] == "wm_done" and "ref=k1" in line), None)
    check(answer and "app=probe" in answer, "a WM_LINE sent to kippsrv is answered by oranger, ref intact")

    subprocess.run(["wtype", "-M", "logo", "-k", "Return", "-m", "logo"],
                   env=dict(wm.env, WAYLAND_DISPLAY=wm.display), check=True)
    keys = [line for line in wm.lines(first) if line[0] == "key"]
    check(keys and not any("event=1" in line for line in keys), "a key press passes through as an event")
    check(not any(line[0] == "key" for line in wm.lines(wm.connect(path))), "a later reader's dump holds no key press")
finally:
    if server:
        server.terminate()
        server.wait()
    wm.close()

sys.exit(1 if headless.failures else 0)
