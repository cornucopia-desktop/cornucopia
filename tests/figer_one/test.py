#!/usr/bin/env python3
"""One figer: a second one hands its query to the running one through kippsrv and exits 0 without a
window, with the claim figer.lua gives. With no running one, or no kippsrv, it goes on to open its own,
which outside sc2 exits 1. A stand-in plays the running figer.
Usage: test.py figer/build/figer. Runs kippsrv's release from vendor/kippsrv in a scratch home."""
import os, select, shutil, signal, socket, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
figer = os.path.abspath(sys.argv[1])
kippsrv = f"{repository}/vendor/kippsrv/bin/kippsrv"
scratch = tempfile.mkdtemp()
runtime = scratch + "/runtime"
os.mkdir(runtime, 0o700)
os.makedirs(scratch + "/share/kippsrv/sources.d")
shutil.copy(f"{repository}/figer/src/figer.lua", scratch + "/share/kippsrv/sources.d/")

environment = {key: value for key, value in os.environ.items()
               if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
environment.update(HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=scratch + "/config",
                   XDG_DATA_HOME=scratch + "/data", XDG_DATA_DIRS=scratch + "/share")


def figer_exit(*arguments):
    """figer's exit code, None when it runs on past 3 seconds."""
    try:
        return subprocess.run([figer, *arguments], env=environment, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3).returncode
    except subprocess.TimeoutExpired:
        return None


class Running:
    """The running figer, as kippsrv sees it: connected as figer, holding the figer fact, its will deleting it."""

    def __init__(self):
        self.connection = socket.socket(socket.AF_UNIX)
        self.connection.connect(f"{runtime}/kippsrv.sock")
        self.connection.sendall(b"connect\tfiger\nwill\tdelete\tfiger\nretain\tfiger\tpid=1\nsubscribe\tfiger/request\n")
        self.heard = b""
        self.hears(b"sync\tfiger/request\n")

    def hears(self, line, timeout=3):
        deadline = time.time() + timeout
        while line not in self.heard and time.time() < deadline:
            if select.select([self.connection], [], [], 0.1)[0]:
                self.heard += self.connection.recv(4096)
        return line in self.heard


check(figer_exit() == 1, "with no kippsrv, figer opens its own")

broker = subprocess.Popen([kippsrv], env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, start_new_session=True)
try:
    for _ in range(50):
        if os.path.exists(f"{runtime}/kippsrv.sock"):
            break
        time.sleep(0.1)
    check(figer_exit() == 1, "with no running figer, figer opens its own")

    running = Running()
    check(figer_exit(":notif") == 0, "with one running, figer exits 0 without opening")
    check(running.hears(b"publish\tfiger/request\tquery=:notif \n"), "the running one gets its query")
    check(figer_exit(":tray", "a\tb") == 0 and running.hears(b"publish\tfiger/request\tquery=:tray ab\n"),
          "a tab in the query is dropped, not taken as a field")
    check(figer_exit() == 0 and running.hears(b"publish\tfiger/request\tquery=\n"), "an empty query is handed on too")

    running.connection.close()
    time.sleep(0.3)
    check(figer_exit() == 1, "once the running one is gone, its will deletes the fact and figer opens its own")
finally:
    os.killpg(broker.pid, signal.SIGKILL)
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
