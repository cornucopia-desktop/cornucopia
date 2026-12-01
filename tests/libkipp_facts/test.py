#!/usr/bin/env python3
"""libkipp's facts: when a publish from the tick fails, as when the broker stops reading, the reader
thread, blocked in its read, wakes, closes the connection and connects again, sending its
subscriptions anew. Usage: test.py. Needs odin."""
import os, socket, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libkipp_facts/helper", f"-collection:libs={repository}/libs",
                "-out:" + helper], check=True)
path = scratch + "/broker.sock"
broker = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
broker.bind(path)
broker.listen()
broker.settimeout(5)


def lines_for(connection, seconds):
    """What the client sends on connection within seconds, line by line."""
    connection.settimeout(0.2)
    received, end = b"", time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            chunk = connection.recv(4096)
        except socket.timeout:
            continue
        if not chunk:
            break
        received += chunk
    return received.decode().splitlines()


client = subprocess.Popen([helper, path])
first, _ = broker.accept()
check("connect\tprobe" in lines_for(first, 0.5), "the client connects")
first.shutdown(socket.SHUT_RD)  # its next publish fails, while the reader waits on a read
try:
    second, _ = broker.accept()
except socket.timeout:
    second = None
check(second is not None, "a failed publish makes the reader close and connect again")
lines = lines_for(second, 1) if second else []
check("subscribe\tprobe/*" in lines, "the subscriptions go again on the new connection")
check("publish\tprobe/ping\tn=1" in lines, "publishes go out on the new connection")

client.kill()
client.wait()
sys.exit(1 if headless.failures else 0)
