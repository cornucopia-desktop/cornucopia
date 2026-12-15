#!/usr/bin/env python3
"""pearuser's command line history file: the read stays capped and keeps only lines the field
could hold, a path that is not a file is refused without hanging, a line run again moves to
the newest, and runs sharing the file keep each other's lines. Usage: test.py. Needs odin."""
import os, subprocess, sys, tempfile, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

LINES = 1000
LINE_BYTES = 1023

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_history/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)


def run(*arguments, environment=None):
    return subprocess.run([helper, *arguments], capture_output=True, timeout=10, env=environment).stdout.decode()


def read(content):
    """The lines kept from a file holding content, or None when refused."""
    path = scratch + "/history"
    with open(path, "wb") as file:
        file.write(content)
    return lines_of(run("read", path))


def lines_of(output):
    word, _, rest = output.partition("\n")
    return rest.splitlines() if word == "ok" else None


check(lines_of(run("read", scratch + "/missing")) == [], "no file is no lines")
check(read(b"") == [], "an empty file is no lines")
check(read(b"ls\npwd") == ["ls", "pwd"], "a last line without a newline is kept")
check(read(b"ls\n\n\npwd\n") == ["ls", "pwd"], "empty lines are dropped")
check(read(b"ls\r\n") == ["ls"], "CRLF line ends are read as line ends")
check(read(b"l\rs\nbad\x1b[31m\nx\x7fy\npwd\n") == ["pwd"], "lines with control characters are dropped")
check(read(b"\xff\xfe\nls\n\xe2\x82\n") == ["ls"], "bad UTF-8 is dropped")
check(read(b"a" * LINE_BYTES + b"\n" + b"b" * (LINE_BYTES + 1) + b"\n") == ["a" * LINE_BYTES], "a line longer than the field holds is dropped")
check(read(b"ls\npwd\nls\n") == ["pwd", "ls"], "a repeated line is kept once, at its last place")
check(read(b"".join(b"line %d\n" % index for index in range(LINES + 50))) == [f"line {index}" for index in range(50, LINES + 50)], "past the cap the oldest go")

big = b"x" * (64 * 1024 * 1024) + b"\n" + b"".join(b"tail %d\n" % index for index in range(10))
kept = read(big)
check(kept == [f"tail {index}" for index in range(10)], "a huge file is read from its tail only, the cut line dropped")

os.mkdir(scratch + "/folder")
check(lines_of(run("read", scratch + "/folder")) is None, "a folder is refused")
os.mkfifo(scratch + "/fifo")
try:
    check(lines_of(run("read", scratch + "/fifo")) is None, "a fifo is refused without waiting on a writer")
except subprocess.TimeoutExpired:
    check(False, "a fifo is refused without waiting on a writer")
os.symlink("/dev/zero", scratch + "/zero")
check(lines_of(run("read", scratch + "/zero")) is None, "a link to a device is refused")

added = run("add", "ls", "cd /tmp", "ls", "", "bad\tline", "pwd")
check(added == "cd /tmp\nls\npwd\n", "add moves a repeat to the newest and skips what the field cannot hold")
check(read(added.encode()) == ["cd /tmp", "ls", "pwd"], "what add writes reads back the same")

shared = scratch + "/shared"
run("append", shared, "ls", "make")
run("append", shared, "pwd")
run("append", shared, "ls", "bad\tline")
check(lines_of(run("read", shared)) == ["make", "pwd", "ls"], "two runs appending to one file keep each other's lines")
run("append", shared, *[f"line {index}" for index in range(2 * LINES + 100)])
check(os.path.getsize(shared) <= 2 * LINES * (LINE_BYTES + 1) and lines_of(run("read", shared))[-1] == f"line {2 * LINES + 99}",
      "a file past twice the cap is written again with what is kept")

base = {"PATH": os.environ["PATH"]}
check(run("path", environment=dict(base, XDG_STATE_HOME="/state", HOME="/home/someone")) == "found /state/pearuser/history\n", "XDG_STATE_HOME first")
check(run("path", environment=dict(base, XDG_STATE_HOME="relative", HOME="/home/someone")) == "found /home/someone/.local/state/pearuser/history\n", "a relative XDG_STATE_HOME is ignored")
check(run("path", environment=dict(base, HOME="relative")) == "none\n", "no absolute home is no path")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
