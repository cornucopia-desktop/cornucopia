#!/usr/bin/env python3
"""fig-session as the desktop relies on it. Usage: test.py oranger/build/oranger. Needs wtype."""
import os, signal, subprocess, sys, tempfile, time, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
marks = scratch + "/marks"


def write(path, text, executable=False):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)
    if executable:
        os.chmod(path, 0o755)


def service(directory, name, body):
    write(f"{scratch}/{directory}/fig/service/{name}/run", f"#!/bin/sh\n{body}\n", executable=True)


def read(name, timeout=5):
    for _ in range(timeout * 10):
        if os.path.exists(f"{marks}/{name}"):
            time.sleep(0.2)
            with open(f"{marks}/{name}") as file:
                return file.read()
        time.sleep(0.1)
    return None


os.makedirs(marks)
os.mkdir(scratch + "/runtime", 0o700)
service("share", "probe", f'echo "$WAYLAND_DISPLAY $DBUS_SESSION_BUS_ADDRESS" > {marks}/probe\necho $$ > {marks}/probe.pid\nexec sleep 1000')
service("share", "replaced", f"echo shipped > {marks}/replaced\nexec sleep 1000")
service("config", "replaced", f"echo user > {marks}/replaced\nexec sleep 1000")
service("share", "kept", f"echo started > {marks}/kept\nexec sleep 1000")
write(f"{scratch}/share/fig/service/kept/down", "")
write(f"{scratch}/autostart.sh", f'#!/bin/sh\necho "$WAYLAND_DISPLAY" >> {marks}/autostart\n', executable=True)
write(f"{scratch}/config/autostart/probe.desktop", f"[Desktop Entry]\nType=Application\nExec={scratch}/autostart.sh\n")
write(f"{scratch}/config/oranger/oranger.lua",
      f"""oranger.bind("SUPER + Return", "Probe", [[echo "$WAYLAND_DISPLAY" > '{marks}/run=bind']])\n""")

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(PATH=f"{repository}/session:{os.path.dirname(os.path.abspath(sys.argv[1]))}:{os.environ['PATH']}",
                   XDG_RUNTIME_DIR=scratch + "/runtime", XDG_CONFIG_HOME=scratch + "/config",
                   XDG_CONFIG_DIRS=scratch + "/none", XDG_DATA_DIRS=scratch + "/share",
                   XDG_STATE_HOME=scratch + "/state", ORANGERDIR=scratch + "/oranger",
                   WLR_BACKENDS="headless", WLR_RENDERER="pixman")
session = subprocess.Popen([f"{repository}/session/fig-session"], env=environment, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    display, _, bus = (read("probe") or "  ").strip().partition(" ")
    check(display and bus, "a shipped service starts with the display and the session bus")
    check(read("replaced") == "user\n", "a user's service replaces the shipped one of its name")
    check(read("kept", timeout=1) is None, "a down file keeps a service off")
    check(read("autostart") == f"{display}\n", "an autostart entry starts once, with the display")

    subprocess.run(["wtype", "-M", "logo", "-k", "Return", "-m", "logo"],
                   env=dict(environment, WAYLAND_DISPLAY=display), check=True)
    check(read("run=bind") == f"{display}\n", "a run= bind runs its whole command, quotes and = intact")

    with open(f"{marks}/probe.pid") as file:
        probe = int(file.read())
    subprocess.run(["pkill", "-x", "-s", str(session.pid), "oranger"])
    try:
        session.wait(timeout=10)
        ended = True
    except subprocess.TimeoutExpired:
        ended = False
    time.sleep(0.5)
    check(ended and not os.path.exists(f"/proc/{probe}"), "when oranger exits, the services stop and the session ends")
finally:
    try:
        os.killpg(session.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
