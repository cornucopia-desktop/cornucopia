#!/usr/bin/env python3
"""cornucopia-session as the desktop relies on it. Usage: test.py oranger/build/oranger."""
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
    write(f"{scratch}/{directory}/cornucopia/service/{name}/run", f"#!/bin/sh\n{body}\n", executable=True)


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
write(f"{scratch}/share/cornucopia/service/kept/down", "")
service("share", "failing", f'echo run >> {marks}/failing\n[ "$(wc -l < {marks}/failing)" -ge 2 ] && exec sleep 1000\nexit 1')
service("share", "finished", f"echo run >> {marks}/finished")
service("share", "environment", f"printf '%s\\n%s\\n' \"$EDITOR\" \"$PATH\" > {marks}/environment\nexec sleep 1000")
# as figer's :env writes it
write(f"{scratch}/config/environment.d/figer.conf",
      '# Written whole by figer\'s :env.\nPATH="$HOME/bin:/opt/bin:$PATH"\nEDITOR="micro"\n')

# A monospace family that is not fontconfig's monospace without cornucopia's, so fc-match shows the alias took.
plain = {key: value for key, value in os.environ.items()}
plain.update(XDG_CONFIG_HOME=scratch + "/config")
default_monospace = subprocess.run(["fc-match", "-f", "%{family[0]}", "monospace"], env=plain, capture_output=True, text=True).stdout
monospaces = subprocess.run(["fc-list", ":spacing=100", "family"], capture_output=True, text=True).stdout.splitlines()
family = next(name.split(",")[0] for name in sorted(monospaces) if name.split(",")[0] != default_monospace)
global_look = f'(look :cells 18 :font-family "{family}")\n'
write(f"{scratch}/share/cornucopia/global.conf", global_look)
for shipped in ("fontconfig-cornucopia.conf", "formjecter.conf"):
    shutil.copy(f"{repository}/session/{shipped}", f"{scratch}/share/cornucopia/{shipped}")
write(f"{scratch}/share/cornucopia/actions.conf", "(action :name shipped)\n")
write(f"{scratch}/config/cornucopia/actions.conf", "(action :name mine)\n")
write(f"{scratch}/share/cornucopia/foot.ini", "[main]\n")
write(f"{scratch}/share/cornucopia/sc2.conf", "(look :cells 18)\n")
write(f"{scratch}/autostart.sh", f'#!/bin/sh\necho "$WAYLAND_DISPLAY" >> {marks}/autostart\n', executable=True)
write(f"{scratch}/config/autostart/probe.desktop", f"[Desktop Entry]\nType=Application\nExec={scratch}/autostart.sh\n")

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(PATH=f"{repository}/session:{os.path.dirname(os.path.abspath(sys.argv[1]))}:"
                        f"{repository}/vendor/forms/formjecter/build:{os.environ['PATH']}",
                   XDG_RUNTIME_DIR=scratch + "/runtime", XDG_CONFIG_HOME=scratch + "/config",
                   XDG_CONFIG_DIRS=scratch + "/none", XDG_DATA_DIRS=scratch + "/share",
                   XDG_STATE_HOME=scratch + "/state", XDG_DATA_HOME=scratch + "/data",
                   WLR_BACKENDS="headless", WLR_RENDERER="pixman")


def start():
    for mark in os.listdir(marks):
        os.remove(f"{marks}/{mark}")
    return subprocess.Popen([f"{repository}/session/cornucopia-session"], env=environment, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def stop(session, signal_number):
    """Kills oranger; true when the session ends and the probe service is gone."""
    probe = int(read("probe.pid"))
    subprocess.run(["pkill", f"-{signal_number}", "-x", "-s", str(session.pid), "oranger"])
    try:
        session.wait(timeout=10)
    except subprocess.TimeoutExpired:
        return False
    time.sleep(0.5)
    return not os.path.exists(f"/proc/{probe}")


sessions = []
try:
    sessions.append(start())
    display, _, bus = (read("probe") or "  ").strip().partition(" ")
    check(display and bus, "a shipped service starts with the display and the session bus")
    check(read("replaced") == "user\n", "a user's service replaces the shipped one of its name")
    check(read("kept", timeout=1) is None, "a down file keeps a service off")
    time.sleep(1.5)
    check(read("failing") == "run\nrun\n", "a service that fails is started again")
    check(read("finished") == "run\n", "a service that exits cleanly is not started again")
    check(read("autostart") == f"{display}\n", "an autostart entry starts once, with the display")
    editor, _, path = (read("environment") or "\n").partition("\n")
    check(editor == "micro" and path.startswith(f"{os.environ['HOME']}/bin:/opt/bin:"),
          "the session's programs get the environment figer's :env writes, $HOME and $PATH expanded")
    with open(f"{scratch}/config/cornucopia/global.conf") as written, open(f"{scratch}/config/cornucopia/actions.conf") as kept:
        check(written.read() == global_look and kept.read() == "(action :name mine)\n",
              "cornucopia's global.conf and actions.conf are written to the config home when missing, never over the user's")
    with open(f"{scratch}/config/foot/foot.ini") as written:
        check(written.read() == "[main]\n", "cornucopia's foot.ini is written to the config home when missing")
    with open(f"{scratch}/config/sc2/sc2.conf") as written:
        check(written.read() == "(look :cells 18)\n", "cornucopia's sc2.conf is written to the config home when missing")
    monospace = subprocess.run(["fc-match", "-f", "%{family[0]}", "monospace"], env=environment, capture_output=True, text=True).stdout
    check(monospace == family, f"every program's monospace is global.conf's :font-family ({family}, not {default_monospace})")
    check(stop(sessions[-1], signal.SIGTERM), "when oranger quits, the services stop and the session ends")

    sessions.append(start())
    read("probe")
    check(stop(sessions[-1], signal.SIGKILL), "when oranger crashes, the services stop and the session ends")

    sessions.append(start())
    read("probe")
    locked = subprocess.run(["oranger", "--lock"], env=environment).returncode == 0
    check(locked and not stop(sessions[-1], signal.SIGKILL), "when oranger crashes while locked, the session goes on")
    check(subprocess.run(["oranger", "--lock"], env=environment).returncode == 0
          and os.path.exists(scratch + "/runtime/oranger.locked"), "and a new oranger is there, locked")
finally:
    for session in sessions:
        try:
            os.killpg(session.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
