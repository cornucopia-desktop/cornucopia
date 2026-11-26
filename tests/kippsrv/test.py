#!/usr/bin/env python3
"""oranger's state as a kippsrv reader sees it, through wm-oranger.lua. Usage: test.py oranger/build/oranger.
Needs foot. Runs kippsrv's release from vendor/kippsrv in a scratch home, never the machine's own."""
import os, signal, socket, subprocess, sys, tempfile, time, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
kippsrv = f"{repository}/vendor/kippsrv/bin/kippsrv"
scratch = tempfile.mkdtemp()
runtime = scratch + "/runtime"
os.mkdir(runtime, 0o700)
os.makedirs(scratch + "/share/kippsrv/sources.d")
shutil.copy(f"{repository}/oranger/src/wm-oranger.lua", scratch + "/share/kippsrv/sources.d/")

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=scratch + "/config",
                   XDG_DATA_HOME=scratch + "/data", XDG_DATA_DIRS=scratch + "/share",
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


def holds(payload, wanted):
    """True when payload has every key=value field of wanted."""
    return payload is not None and set(wanted.split("\t")) <= set(payload.split("\t"))


def wait_for(wanted, gone=(), timeout=6):
    """True once every topic in wanted holds its fields and no topic in gone is held."""
    for _ in range(timeout * 10):
        current = values()
        if all(holds(current.get(topic), payload) for topic, payload in wanted.items()) \
                and not any(topic in current for topic in gone):
            return True
        time.sleep(0.1)
    print("     kippsrv holds:", values())
    return False


def request(topic, payload):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.connect(f"{runtime}/kippsrv.sock")
        connection.sendall(f"connect\tfeeder\npublish\t{topic}\t{payload}\n".encode())
        time.sleep(0.2)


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

    foot = start(["foot", "--app-id=probe", "--title=probe", "sleep", "1000"])
    processes.append(foot)
    check(wait_for({"title/HEADLESS-1": "text=probe", "app/HEADLESS-1": "id=probe",
                    "tag/HEADLESS-1/1": "state=focused,occupied"}),
          "a new window's title, app and tag reach kippsrv")

    request("oranger/tag", "tag=2")
    check(wait_for({"tag/HEADLESS-1/2": "state=focused", "tag/HEADLESS-1/1": "state=occupied"}),
          "a request to oranger/tag through kippsrv switches the tag")
    check(wait_for({}, gone=["title/HEADLESS-1", "app/HEADLESS-1"]),
          "with no window shown, the title and app are deleted, not left empty")

    broker.terminate()
    broker.wait(timeout=5)
    if os.path.exists(f"{runtime}/kippsrv.state"):
        os.remove(f"{runtime}/kippsrv.state")
    broker = start([kippsrv])
    processes.append(broker)
    check(wait_for({"tag/HEADLESS-1/2": "state=focused", "tag/HEADLESS-1/1": "state=occupied"}),
          "a restarted kippsrv gets oranger's state back")

    os.killpg(foot.pid, signal.SIGKILL)
    check(wait_for({}, gone=["tag/HEADLESS-1/1"]), "a tag whose last window closes is deleted")

    oranger.terminate()
    oranger.wait(timeout=5)
    # kippsrv dials a closed socket three times, 2 s apart, before it calls the source offline
    check(wait_for({"status/oranger": "state=offline"}, timeout=12), "when oranger quits, kippsrv reads it as offline")
finally:
    for process in processes:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
