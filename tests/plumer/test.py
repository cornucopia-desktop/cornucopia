#!/usr/bin/env python3
"""plumer as the drawer relies on it. Usage: test.py oranger/build/oranger plumer. Needs foot and wtype."""
import os, pty, select, signal, subprocess, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

CONFIG = """
oranger.slot("bottom", { app = "plumer" })
oranger.bind("SUPER + X", "Chain", "echo bound-$((6*7)) && :focus #+1")
oranger.builtin("slow", function() local start = os.clock() while os.clock() - start < 0.5 do end end)
"""


class Plumer:
    """plumer on a pty of its own, as foot would run it."""

    def __init__(self, binary, environment):
        self.process, self.terminal = pty.fork()
        if self.process == 0:
            os.execve(binary, [binary], environment)
        self.output = ""

    def type(self, text):
        os.write(self.terminal, text.encode())

    def wait_for(self, text, seconds=3):
        """True once text shows in what plumer wrote since the last wait."""
        deadline = time.time() + seconds
        while text not in self.output and time.time() < deadline:
            if select.select([self.terminal], [], [], 0.1)[0]:
                self.output += os.read(self.terminal, 65536).decode(errors="replace")
        found = text in self.output
        self.output = self.output[self.output.index(text) + len(text):] if found else ""
        return found

    def close(self):
        os.kill(self.process, signal.SIGKILL)
        os.waitpid(self.process, 0)


def focused(stream):
    return [line[2] for line in stream if line[0] == "focus"]


def drawer_shown():
    """The bottom slot's state, from a fresh connection's dump."""
    reader = oranger.connect()
    shown = any(line[:3] == ["slot", "bottom", "shown=1"] for line in oranger.lines(reader))
    reader.close()
    return shown


oranger = headless.Oranger(sys.argv[1], CONFIG)
binary = os.path.abspath(sys.argv[2])
plumer = Plumer(binary, oranger.env)
other = None
try:
    oranger.window("a")
    oranger.window("b")
    oranger.lines()
    plumer.type(":focus #+1\r")
    check(focused(oranger.lines()) != [], "a typed :focus #+1 reaches oranger and moves the focus")

    plumer.type(":frob\r")
    check(plumer.wait_for("unknown builtin :frob"), "a builtin oranger lacks shows oranger's error")

    oranger.reader.sendall(b"WM_LINE\tref=other\tstep=:slow\n")
    plumer.type(":frob\r")
    check(plumer.wait_for("unknown builtin :frob"), "plumer takes its own answer, not another reader's")

    other = Plumer(binary, oranger.env)
    time.sleep(0.5)
    subprocess.run(["wtype", "-M", "logo", "-k", "x", "-m", "logo"],
                   env=dict(oranger.env, WAYLAND_DISPLAY=oranger.display), check=True)
    check(plumer.wait_for("bound-42") and focused(oranger.lines()) != [],
          "a line= bind runs its chain, shell step and WM step")
    check(not other.wait_for("bound-42", seconds=1), "a second plumer types but does not run binds")

    plumer.type("sleep 30\r")
    time.sleep(0.5)
    plumer.type("\x03")
    plumer.type("echo alive-$((1+1))\r")
    check(plumer.wait_for("alive-2"), "ctrl+c ends the job, not plumer")

    plumer.type("seq 100000 | :focus # | wc -l\r")
    check(plumer.wait_for("100000"), "a feed bigger than a pipe buffer crosses a WM step")

    plumer.type("echo $pl_dir\r")
    check(plumer.wait_for("fields unbuilt"), "a $pl_ field reports that fields are unbuilt")

    oranger.window("plumer")
    if drawer_shown():
        plumer.type(":toggle bottom\r")
        oranger.lines()
    hidden = not drawer_shown()
    plumer.type("false\r")
    oranger.lines()
    check(hidden and drawer_shown(), "a failed job shows the hidden drawer")

    oranger.process.terminate()
    oranger.process.wait()
    oranger.process = subprocess.Popen([os.path.abspath(sys.argv[1])], env=oranger.env, stderr=subprocess.DEVNULL)
    while not os.path.exists(oranger.path):
        time.sleep(0.1)
    oranger.reader = oranger.connect()
    oranger.lines()
    time.sleep(2.5)
    plumer.type(":layout monocle\r")
    check(any(line[0] == "layout" and "name=monocle" in line for line in oranger.lines()),
          "plumer reconnects when oranger restarts")
finally:
    plumer.close()
    if other:
        other.close()
    oranger.close()
sys.exit(headless.failures != 0)
