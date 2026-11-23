#!/usr/bin/env python3
# (hole test-kippsrv-relay :tags test :needs oranger-socket) checks oranger dialing kippsrv; should check the same facts through wm-oranger.lua.
"""oranger's state as a kippsrv reader sees it. Usage: test.py oranger/build/oranger. Needs foot.
Runs kippsrv's release from vendor/kippsrv in a scratch home, never the machine's own."""
import os, signal, subprocess, sys, tempfile, time, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
kippsrv = f"{repository}/vendor/kippsrv/bin/kippsrv"
scratch = tempfile.mkdtemp()
runtime = scratch + "/runtime"
os.mkdir(runtime, 0o700)

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=scratch + "/config",
                   XDG_DATA_HOME=scratch + "/data", XDG_DATA_DIRS=scratch + "/none",
                   WLR_BACKENDS="headless", WLR_RENDERER="pixman")


def start(command):
    return subprocess.Popen(command, env=environment, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def values():
    """kippsrv's retained values, topic to payload, from its state file."""
    try:
        with open(f"{runtime}/kippsrv.state") as file:
            lines = [line.rstrip("\n").split("\t") for line in file]
    except FileNotFoundError:
        return {}
    return {fields[1]: "\t".join(fields[2:]) for fields in lines if len(fields) > 1}


def wait_for(wanted, timeout=6):
    """True once every topic in wanted holds its payload."""
    for _ in range(timeout * 10):
        current = values()
        if all(current.get(topic) == payload for topic, payload in wanted.items()):
            return True
        time.sleep(0.1)
    print("     kippsrv holds:", values())
    return False


processes = []
try:
    oranger = start([sys.argv[1]])
    processes.append(oranger)
    for _ in range(50):
        if os.path.exists(f"{runtime}/wayland-0"):
            break
        time.sleep(0.1)
    environment["WAYLAND_DISPLAY"] = "wayland-0"

    time.sleep(0.5)
    broker = start([kippsrv])
    processes.append(broker)
    check(wait_for({"status/oranger": "state=online", "focus": "mon=HEADLESS-1",
                    "tag/HEADLESS-1/1": "state=focused"}),
          "a kippsrv started after oranger gets oranger's tags and focus")

    processes.append(start(["foot", "--app-id=probe", "--title=probe", "sleep", "1000"]))
    check(wait_for({"title/HEADLESS-1": "text=probe", "app/HEADLESS-1": "id=probe",
                    "tag/HEADLESS-1/1": "state=focused,occupied"}),
          "a new window's title, app and tag reach kippsrv")

    broker.terminate()
    broker.wait(timeout=5)
    if os.path.exists(f"{runtime}/kippsrv.state"):
        os.remove(f"{runtime}/kippsrv.state")
    broker = start([kippsrv])
    processes.append(broker)
    check(wait_for({"title/HEADLESS-1": "text=probe", "tag/HEADLESS-1/1": "state=focused,occupied"}),
          "a restarted kippsrv gets oranger's state back")

    oranger.terminate()
    oranger.wait(timeout=5)
    check(wait_for({"status/oranger": "state=offline"}), "when oranger quits, kippsrv reads it as offline")
finally:
    for process in processes:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
