#!/usr/bin/env python3
"""libkipp against kippsrv's release: retain, hold, delete, subscribe, and all kept across a kippsrv restart.
Usage: test.py. Needs odin."""
import os, select, signal, socket, subprocess, sys, tempfile, time, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
kippsrv = f"{repository}/vendor/kippsrv/bin/kippsrv"
scratch = tempfile.mkdtemp()
runtime = scratch + "/runtime"
sock = runtime + "/kippsrv.sock"
os.mkdir(runtime, 0o700)
os.makedirs(scratch + "/config/kippsrv/sources.d")
with open(scratch + "/config/kippsrv/sources.d/probe.lua", "w") as file:
    file.write('source { name = "probe", retains = {"status/probe", "probe/*"} }\n')

helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libkipp/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

environment = dict(os.environ, HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=scratch + "/config",
                   XDG_DATA_HOME=scratch + "/data", XDG_DATA_DIRS=scratch + "/none")


def start_broker():
    broker = subprocess.Popen([kippsrv], env=environment, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    for _ in range(50):
        if os.path.exists(sock):
            break
        time.sleep(0.1)
    return broker


def stop_broker(broker):
    broker.terminate()
    broker.wait(timeout=5)
    for leftover in (sock, runtime + "/kippsrv.state"):
        if os.path.exists(leftover):
            os.remove(leftover)


def value(topic, timeout=5):
    """The payload kippsrv holds for topic, once it holds one."""
    for _ in range(timeout * 10):
        try:
            with open(runtime + "/kippsrv.state") as file:
                for line in file:
                    fields = line.rstrip("\n").split("\t")
                    if len(fields) > 2 and fields[1] == topic:
                        return "\t".join(fields[2:])
        except FileNotFoundError:
            pass
        time.sleep(0.1)
    return None


def gone(topic, timeout=5):
    """True once kippsrv no longer holds topic."""
    for _ in range(timeout * 10):
        with open(runtime + "/kippsrv.state") as file:
            if not any(line.split("\t")[1:2] == [topic] for line in file):
                return True
        time.sleep(0.1)
    return False


def publish(topic, payload):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.connect(sock)
        connection.sendall(f"connect\tfeeder\npublish\t{topic}\t{payload}\n".encode())
        time.sleep(0.2)


heard = b""


def hears(line, timeout=5):
    """True once the helper has printed line."""
    global heard
    deadline = time.time() + timeout
    while line.encode() + b"\n" not in heard and time.time() < deadline:
        if select.select([probe.stdout], [], [], 0.1)[0]:
            heard += os.read(probe.stdout.fileno(), 4096)
    return line.encode() + b"\n" in heard


processes = []
try:
    broker = start_broker()
    processes.append(broker)
    probe = subprocess.Popen([helper, sock], env=environment, stdout=subprocess.PIPE, start_new_session=True)
    processes.append(probe)

    check(value("status/probe") == "state=online", "a libkipp retain reaches kippsrv")
    publish("probe/ping", "v=1")
    check(hears("publish probe/ping 1"), "a libkipp subscription gets what matches it, parsed")
    check(value("probe/held") == "v=1", "a second libkipp retain reaches kippsrv")
    check(value("probe/kept") == "v=1", "a libkipp hold made before the first connect reaches kippsrv")
    publish("probe/drop", "v=1")
    check(hears("delete probe/held "), "a libkipp delete comes back to its subscriber as a delete")
    check(gone("probe/held"), "a libkipp delete makes kippsrv forget the topic")

    stop_broker(broker)
    broker = start_broker()
    processes.append(broker)
    check(value("status/probe", timeout=8) == "state=online", "after a kippsrv restart, libkipp connects again")
    publish("probe/ping", "v=2")
    check(hears("publish probe/ping 2"), "after a kippsrv restart, the subscription is sent again")
    check(value("probe/kept") == "v=1", "after a kippsrv restart, the held value is sent again")

    probe.kill()
    probe.wait()
    time.sleep(0.5)
    check(value("status/probe") == "state=offline", "after a kippsrv restart, the will is sent again")
finally:
    for process in processes:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
