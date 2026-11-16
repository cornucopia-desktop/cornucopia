#!/usr/bin/env python3
"""plumer as the drawer relies on it. Usage: test.py oranger/build/oranger plumer. Needs foot, wtype and odin."""
import os, pty, select, signal, subprocess, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

CONFIG = """
oranger.slot("bottom", { app = "plumer" })
oranger.bind("SUPER + X", "Chain", "echo bound-$((6*7)) && :focus #+1")
"""


class Plumer:
    """plumer on a pty of its own, as foot would run it."""

    def __init__(self, binary, environment):
        self.process, self.terminal = pty.fork()
        if self.process == 0:
            os.execve(binary, [binary], environment)
        self.output = ""
        self.transcript = ""

    def type(self, text):
        os.write(self.terminal, text.encode())

    def wait_for(self, text, seconds=3):
        """True once text shows in what plumer wrote since the last wait."""
        deadline = time.time() + seconds
        while text not in self.output and time.time() < deadline:
            if select.select([self.terminal], [], [], 0.1)[0]:
                try:
                    written = os.read(self.terminal, 65536).decode(errors="replace")
                except OSError:
                    break  # plumer is gone
                self.output += written
                self.transcript += written
        found = text in self.output
        self.output = self.output[self.output.index(text) + len(text):] if found else ""
        return found

    def close(self):
        os.kill(self.process, signal.SIGKILL)
        os.waitpid(self.process, 0)


def paused(action):
    """Runs action with oranger stopped, so answers wait until it resumes."""
    oranger.process.send_signal(signal.SIGSTOP)
    try:
        action()
        time.sleep(0.3)
    finally:
        oranger.process.send_signal(signal.SIGCONT)


def focused(stream):
    return [line[2] for line in stream if line[0] == "focus"]


def got(pid, expected, seconds=2):
    """True once the app under pid took expected as its last line."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if subprocess.run([helper, "get", str(pid), "got"], capture_output=True, text=True).stdout == expected:
            return True
        time.sleep(0.05)
    return False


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

    paused(lambda: (oranger.reader.sendall(b"WM_LINE\tref=other\tstep=:focus #\n"), plumer.type(":frob\r")))
    check(plumer.wait_for("unknown builtin :frob"), "plumer takes its own answer, not another reader's")

    other = Plumer(binary, oranger.env)
    time.sleep(0.5)
    subprocess.run(["wtype", "-M", "logo", "-k", "x", "-m", "logo"],
                   env=dict(oranger.env, WAYLAND_DISPLAY=oranger.display), check=True)
    check(plumer.wait_for("bound-42") and focused(oranger.lines()) != [],
          "a line= bind runs its chain, shell step and WM step")
    check(not other.wait_for("bound-42", seconds=1), "a second plumer types but does not run binds")

    plumer.type("sleep 30 || :frob\r")
    time.sleep(0.5)
    plumer.type("\x03")
    check(not plumer.wait_for("unknown builtin :frob", seconds=1), "ctrl+c on a job ends the whole line")
    plumer.type("echo alive-$((1+1))\r")
    check(plumer.wait_for("alive-2"), "ctrl+c ends the job, not plumer")

    paused(lambda: (plumer.type(":focus # && echo after-$((2+3))\r"), time.sleep(0.3), plumer.type("\x03"),
                    plumer.type("sleep 2 && :frob\r")))
    check(not plumer.wait_for("unknown builtin :frob", seconds=0.6),
          "a dropped line's late answer does not move the next line on")
    check(plumer.wait_for("unknown builtin :frob") and "after-5" not in plumer.transcript,
          "ctrl+c drops a line waiting on oranger, and the next line runs")

    plumer.type("seq 100000 | :focus # | wc -l\r")
    check(plumer.wait_for("100000"), "a feed bigger than a pipe buffer crosses a WM step")

    oranger.process.send_signal(signal.SIGSTOP)
    plumer.type(":focus # && sleep 0.5 && echo raced-$((4*4))\r")
    time.sleep(0.3)
    os.kill(plumer.process, signal.SIGSTOP)
    oranger.process.send_signal(signal.SIGCONT)
    time.sleep(0.3)
    plumer.type("echo after-$((5*5))\r")
    os.kill(plumer.process, signal.SIGCONT)
    check(plumer.wait_for("raced-16") and plumer.wait_for("after-25"),
          "typing that arrives with an answer waits for the job that answer starts")

    # Two apps with fields, each under foot as a wrapper that did not exec; # is the newer.
    helper = headless.fields_helper()
    oranger.window("receiver", [helper, "app", "receiver"])
    oranger.window("sender", [helper, "app", "sender"])
    receiver, sender = oranger.windows[-2].pid, oranger.windows[-1].pid
    time.sleep(0.3)
    plumer.type("echo $pl_dir\r")
    check(plumer.wait_for("/tmp/sender"), "a field with no address is the focused window's")
    plumer.type("printf '<%s>' $pl_sel\r")
    check(plumer.wait_for("<one><two words>"), "inside a command a field is quoted words, one per line")
    plumer.type("$pl_sel | tr a-z A-Z\r")
    check(plumer.wait_for("ONE\r\nTWO WORDS"), "a field alone as the first stage is the feed")
    plumer.type("$pl_sel | :send #+1 :put\r")
    check(got(receiver, ":put") and subprocess.run([helper, "get", str(receiver), "feed"], capture_output=True,
                                                    text=True).stdout == "one\ntwo words",
          "a field piped into :send reaches the next window with its feed")
    plumer.type(":send #+1 'a && b'\r")
    check(got(receiver, "a && b"), "a quoted chain goes to the app whole")
    plumer.type("printf '<%s>' #+1$pl_dir $pl_sel\r")
    check(plumer.wait_for("</tmp/receiver><one><two words>"),
          "a shell word that starts with an address is a field, not a comment")
    plumer.type(":send # to-#+1$pl_dir\r")
    check(got(sender, "to-/tmp/receiver"), "a field with an address reads that window's")
    plumer.type("echo $pl_nothing\r")
    check(plumer.wait_for("# has no $pl_nothing"), "a missing field is an error")
    plumer.type(":send #+2 :put\r")
    check(plumer.wait_for("#+2 takes no lines"), "an app with no inbox is an error")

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
