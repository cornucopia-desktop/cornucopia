#!/usr/bin/env python3
"""oranger's wire, as its readers rely on it. Usage: test.py <oranger binary>. Needs foot."""
import os, shutil, socket, subprocess, sys, tempfile, time

binary = os.path.abspath(sys.argv[1])
scratch = tempfile.mkdtemp()
os.mkdir(scratch + "/runtime", 0o700)
env = dict(os.environ, XDG_RUNTIME_DIR=scratch + "/runtime", XDG_CONFIG_HOME=scratch + "/config",
           ORANGERDIR=scratch + "/oranger", WLR_BACKENDS="headless", WLR_RENDERER="pixman")
path = scratch + "/oranger/kipp"
failures = 0


def check(condition, requirement):
    global failures
    print(("ok   " if condition else "FAIL ") + requirement)
    failures += not condition


def connect():
    reader = socket.socket(socket.AF_UNIX)
    reader.connect(path)
    reader.settimeout(0.7)
    return reader


def lines(reader):
    data = b""
    try:
        while chunk := reader.recv(65536):
            data += chunk
    except socket.timeout:
        pass
    return [line.split("\t") for line in data.decode().splitlines()]


def window(app):
    return subprocess.Popen(["foot", "-a", app], env=dict(env, WAYLAND_DISPLAY=display),
                            stderr=subprocess.DEVNULL)


def wins(stream):
    return {line[1]: dict(field.split("=", 1) for field in line[2:]) for line in stream if line[0] == "win"}


wm = subprocess.Popen([binary], env=env, stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        if os.path.exists(path):
            break
        time.sleep(0.1)
    reader = connect()
    greeting = lines(reader)
    kinds = [line[0] for line in greeting]
    check(greeting[:1] == [["version", "1", "oranger", "proto=1"]], "a connection starts with the version line")
    check(kinds[-1:] == ["sync"] and kinds.count("sync") == 1, "the dump ends with one sync")
    check({"display", "mon", "ws", "seat"} <= set(kinds), "the dump holds display, mon, ws and seat")
    display = next(line[1] for line in greeting if line[0] == "display")

    first = window("first")
    time.sleep(1)
    second = window("second")
    time.sleep(1)
    opened = wins(lines(reader))
    apps = {fields["app"]: identifier for identifier, fields in opened.items()}
    check({"first", "second"} <= set(apps), "a mapped window arrives as a win fact after sync")

    references = [f"t{index}" for index in range(5)]
    for reference in references:
        reader.sendall(f"WM_LINE\tref={reference}\tstep=:where #\n".encode())
    answers = [line for line in lines(reader) if line[0] in ("wm_done", "error")]
    echoed = [field[4:] for line in answers for field in line if field.startswith("ref=")]
    check(echoed == references, "every WM_LINE gets exactly one answer, in order")

    first.terminate()
    first.wait()
    time.sleep(0.5)
    closed = lines(reader)
    check(["drop", "win", apps["first"]] in closed, "a closed window's win is dropped")
    check(apps["first"] not in wins(lines(connect())), "a later reader's dump has no closed window")
    second.terminate()
finally:
    wm.terminate()
    wm.wait()
    shutil.rmtree(scratch)

sys.exit(1 if failures else 0)
