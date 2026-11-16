#!/usr/bin/env python3
"""The fields memfd between an app and plumer, as docs/sc2-fields.md has it. Usage: test.py."""
import os, signal, subprocess, sys, tempfile, time

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "tests"))
import headless
from headless import check

build = tempfile.mkdtemp()
helper = os.path.join(build, "helper")
subprocess.run([os.path.join(ROOT, "libsc2fields", "build.sh")], check=True)
subprocess.run(["odin", "build", os.path.join(ROOT, "tests", "sc2_fields", "helper"), "-out:" + helper], check=True)


def run(*arguments, feed=b""):
    result = subprocess.run([helper, *map(str, arguments)], input=feed, capture_output=True)
    return result.stdout.decode()


def got(pid, name, expected, seconds=2):
    """True once the app's field holds expected."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if run("get", pid, name) == expected:
            return True
        time.sleep(0.02)
    return False


# The app sits under a shell that does not exec it, as a wrapper might, idle on its input
# eventfd as under a host; only the library's own thread ever writes that eventfd.
input_event = os.eventfd(0)
wrapper = subprocess.Popen(["sh", "-c", '"$0" app; :', helper], stdout=subprocess.PIPE, pass_fds=[input_event],
                           env={**os.environ, "SC2_INPUT_FD": str(input_event)})
app = int(wrapper.stdout.readline().split()[1])
os.close(input_event)

try:
    check(run("get", wrapper.pid, "sel") == "one\ntwo words", "a field is read through a wrapper that did not exec")
    check(run("get", wrapper.pid, "gone") == "missing\n", "a removed field is missing")
    check(run("get", wrapper.pid, "nothing") == "missing\n", "a field never set is missing")
    lone = subprocess.Popen(["sleep", "10"])
    check(run("get", lone.pid, "sel") == "no fields\n", "a process with no fields under it says so")
    lone.kill()

    feed = os.urandom(3 * 1024 * 1024).hex().encode()[:3 * 1024 * 1024]
    check(run("put", wrapper.pid, ":put here", feed=feed) == "sent\n", "a line and its feed go into the inbox")
    check(got(wrapper.pid, "got", ":put here"), "a line wakes the idle app, which takes it")
    check(run("get", wrapper.pid, "feed") == feed.decode(), "the feed arrives whole")

    os.kill(app, signal.SIGSTOP)
    first = run("put", app, "first")
    second = run("put", app, "second")
    os.kill(app, signal.SIGCONT)
    check(first == "sent\n" and second == "busy\n", "a line the app has not taken makes the inbox busy")
    check(got(app, "got", "first"), "the busy put left the first line alone")
    check(run("put", app, "next") == "sent\n", "taking the line frees the inbox")

    check(run("put", app, "big", feed=b"x" * (16 * 1024 * 1024)) == "too big\n", "a feed past the inbox is too big")

    run("put", app, "churn")
    time.sleep(0.1)
    check(run("watch", app) == "torn 0\n", "a reader never sees a field half written")
finally:
    wrapper.kill()
    os.kill(app, signal.SIGKILL)

sys.exit(headless.failures != 0)
