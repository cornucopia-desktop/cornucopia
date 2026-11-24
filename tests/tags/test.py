#!/usr/bin/env python3
# (hole test-tags-unplug :tags test) unplugging an output and plugging it back (sway's evacuate and restore) is untested; it needs wlr-randr or an output-management client to turn HEADLESS-2 off and on.
"""Shared tags on two monitors, as sway's workspaces work, read from oranger.sock.
Usage: test.py oranger/build/oranger. Needs foot."""
import os, select, signal, socket, subprocess, sys, tempfile, time, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

scratch = tempfile.mkdtemp()
runtime = scratch + "/runtime"
os.mkdir(runtime, 0o700)

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=scratch + "/config",
                   WLR_BACKENDS="headless", WLR_RENDERER="pixman", WLR_HEADLESS_OUTPUTS="2")

facts = {}
held = b""


def start(command):
    return subprocess.Popen(command, env=environment, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def read(connection, seconds):
    """Applies every retain and delete that arrives within seconds."""
    global held
    deadline = time.time() + seconds
    while time.time() < deadline:
        if not select.select([connection], [], [], 0.05)[0]:
            continue
        held += connection.recv(65536)
        while b"\n" in held:
            line, _, held = held.partition(b"\n")
            fields = line.decode().split("\t")
            if fields[0] == "retain":
                facts[fields[1]] = "\t".join(fields[2:])
            elif fields[0] == "delete":
                facts.pop(fields[1], None)


def wait_for(connection, wanted, gone=(), timeout=5):
    """True once every topic in wanted holds its payload and no topic in gone is held."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        read(connection, 0.1)
        if all(facts.get(topic) == payload for topic, payload in wanted.items()) \
                and not any(topic in facts for topic in gone):
            return True
    print("     oranger holds:", facts)
    return False


def request(connection, tag):
    connection.sendall(f"publish\toranger/tag\ttag={tag}\n".encode())


processes = []
try:
    processes.append(start([sys.argv[1]]))
    for _ in range(50):
        if os.path.exists(f"{runtime}/oranger.sock"):
            break
        time.sleep(0.1)
    environment["WAYLAND_DISPLAY"] = "wayland-0"
    connection = socket.socket(socket.AF_UNIX)
    connection.connect(f"{runtime}/oranger.sock")

    read(connection, 1)
    shown = sorted(topic for topic, payload in facts.items() if topic.startswith("tag/") and payload == "state=focused")
    check(shown in (["tag/HEADLESS-1/1", "tag/HEADLESS-2/2"], ["tag/HEADLESS-1/2", "tag/HEADLESS-2/1"]),
          "each monitor starts on its own tag, the lowest free one in the order they appear")
    # which monitor took which tag is wlroots' order of announcing them
    first = facts["focus"].split("=")[1]
    second = "HEADLESS-2" if first == "HEADLESS-1" else "HEADLESS-1"
    first_tag = 1 if f"tag/{first}/1" in facts else 2
    second_tag = 3 - first_tag

    request(connection, second_tag)
    check(wait_for(connection, {"focus": f"mon={second}", f"tag/{second}/{second_tag}": "state=focused"},
                   gone=[f"tag/{first}/{second_tag}"]),
          "a tag shown on another monitor takes the focus there, and stays shown on that one monitor")

    processes.append(start(["foot", "--app-id=probe", "--title=probe", "sleep", "1000"]))
    check(wait_for(connection, {f"tag/{second}/{second_tag}": "state=focused,occupied", f"title/{second}": "text=probe"}),
          "a new window opens on the focused monitor's tag")

    request(connection, 3)
    check(wait_for(connection, {"focus": f"mon={second}", f"tag/{second}/3": "state=focused",
                                f"tag/{second}/{second_tag}": "state=occupied"}),
          "a free tag opens on the focused monitor, and the tag left behind keeps living there")

    request(connection, first_tag)
    check(wait_for(connection, {"focus": f"mon={first}"}), "switching to a tag on the other monitor moves the focus")

    request(connection, second_tag)
    check(wait_for(connection, {"focus": f"mon={second}", f"tag/{second}/{second_tag}": "state=focused,occupied"},
                   gone=[f"tag/{first}/{second_tag}"]),
          "a hidden tag with windows is shown on the monitor it lives on, not pulled to the focused one")
finally:
    for process in processes:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
