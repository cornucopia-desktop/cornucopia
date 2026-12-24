#!/usr/bin/env python3
"""The lock screen: what a locked session gives away, and what opens it.
Usage: test.py oranger/build/oranger. Needs foot, wtype and user namespaces.
oranger runs with a PAM login file of the test's own, in a mount namespace, so no real password is used."""
import os, shutil, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

PASSWORD = "oränge 1"
LOCKED, OPEN = {"lock": "state=on"}, {"lock": "state=off"}
binary = os.path.abspath(sys.argv[1])
scratch = tempfile.mkdtemp()


def script(name, text):
    path = f"{scratch}/{name}"
    with open(path, "w") as file:
        file.write("#!/bin/sh\n" + text)
    os.chmod(path, 0o755)
    return path


# "crash" kills the process that asks, as a broken PAM module would.
verdict = script("verdict", f"""password=$(tr -d '\\0')
[ "$password" = crash ] && kill -KILL $PPID
[ "$password" = "{PASSWORD}" ]
""")
with open(scratch + "/login", "w") as file:
    file.write(f"auth required pam_exec.so quiet expose_authtok {verdict}\n")
wrapped = script("oranger", f"""exec unshare --map-current-user --keep-caps -m \\
	sh -c 'mount --bind {scratch}/login /etc/pam.d/login && exec {binary}'
""")

typed = scratch + "/typed"


def lock():
    return subprocess.run([binary, "--lock"], env=oranger.environment).returncode == 0


def client_build():
    """Builds client.c; returns its path."""
    here = os.path.dirname(os.path.abspath(__file__))
    protocol = here + "/../../vendor/sc2/vendor/wayland-protocols/staging/ext-session-lock/ext-session-lock-v1.xml"
    subprocess.run(["wayland-scanner", "client-header", protocol, scratch + "/ext-session-lock-v1.h"], check=True)
    subprocess.run(["wayland-scanner", "private-code", protocol, scratch + "/protocol.c"], check=True)
    flags = subprocess.run(["pkg-config", "--cflags", "--libs", "wayland-client"], capture_output=True, text=True, check=True).stdout.split()
    subprocess.run(["cc", "-Wall", "-Wextra", "-I", scratch, here + "/client.c", scratch + "/protocol.c", *flags,
                    "-o", scratch + "/client"], check=True)
    return scratch + "/client"


def kill_client():
    oranger.processes[-1].kill()
    oranger.processes[-1].wait()


def enter(password):
    oranger.type(password, "-k", "Return")


def click():
    """On each monitor, beside the lock's panel; the window writes down each click it gets."""
    for x in (2880, 960):  # the window's monitor last, as a click takes the focus there
        oranger.point(pointer, x, 200, "click")


def window_text():
    with open(typed, encoding="latin-1") as file:
        return file.read()


def until(true, timeout=5):
    """Whether true() comes to hold within timeout."""
    deadline = time.time() + timeout
    while not true() and time.time() < deadline:
        time.sleep(0.05)
    return true()


def stays_locked(seconds=1):
    """The check answers well within this; the session is still locked after it."""
    oranger.read(seconds)
    return oranger.facts["lock"] == "state=on"


def marked():
    return os.path.exists(oranger.environment["XDG_RUNTIME_DIR"] + "/oranger.locked")


pointer = headless.pointer_helper()
client = client_build()
oranger = headless.Oranger(wrapped, outputs=2, config="(keyboard :mod super)\n(bind :keys \"mod+2\" (:tag 2))\n")
try:
    check(oranger.wait_for(OPEN), "a session starts open")
    oranger.start(["foot", "sh", "-c", f"stty -echo; printf '\\033[?1000h'; cat > {typed}"])
    until(lambda: os.path.exists(typed))
    time.sleep(0.3)
    click()
    enter("before")
    check(until(lambda: "\x1b[M" in window_text() and window_text().endswith("before\n")),
          "a window gets clicks and what is typed")
    before = window_text()

    check(lock(), "oranger --lock returns once every monitor shows the lock")
    check(oranger.wait_for(LOCKED), "the socket says the session is locked")
    shown = dict(oranger.facts)
    oranger.type("-M", "logo", "2", "-m", "logo")
    oranger.read(0.5)
    check(oranger.facts == shown, "a bind does nothing while locked")
    click()
    oranger.type("-k", "Escape")
    enter("wrong")
    check(stays_locked(), "a wrong password does not open it")
    enter("crash")
    check(stays_locked(), "a password check that crashes does not open it")
    enter(PASSWORD)
    check(oranger.wait_for(OPEN), "the right password opens it, after those")
    check(window_text() == before, "the window got nothing of what was typed while locked")
    enter("after")
    check(until(lambda: window_text() == before + "after\n"), "the window has the keyboard again, and got no click")

    oranger.start([client])
    check(oranger.wait_for(LOCKED), "a lock client of the user's own locks the session")
    oranger.processes[-1].terminate()
    check(oranger.wait_for(OPEN), "and unlocks it")

    oranger.start([client])
    oranger.wait_for(LOCKED)
    kill_client()
    click()
    check(stays_locked(), "when that client dies the session stays locked")
    oranger.type(PASSWORD + "éx", "-k", "BackSpace", "-k", "BackSpace", "-k", "Return")
    check(oranger.wait_for(OPEN), "and oranger's own screen takes the password, mistypes erased")
    enter("last")
    check(until(lambda: window_text() == before + "after\nlast\n"), "a click then reached no window either")

    lock()
    oranger.type("half")
    oranger.start([client])
    time.sleep(0.5)
    kill_client()
    enter(PASSWORD)
    check(oranger.wait_for(OPEN), "a client can take over from oranger's screen, which comes back empty")

    lock()
    subprocess.run(["pkill", "-KILL", "-x", "-s", str(oranger.processes[0].pid), "oranger"])
    oranger.processes[0].wait()
    oranger.start([wrapped])
    until(lambda: subprocess.run(["wtype", ""], env=oranger.environment, stderr=subprocess.DEVNULL).returncode == 0)
    check(marked(), "an oranger started after a crash while locked begins locked")
    enter(PASSWORD)
    check(until(lambda: not marked()), "and the password opens it")
finally:
    oranger.stop()
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
