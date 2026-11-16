"""Headless oranger for the tests: start it, read its socket, open windows, run plumer on a pty."""
import os, pty, select, shutil, signal, socket, subprocess, tempfile, time


class Oranger:
    def __init__(self, binary, config=None, renderer="pixman"):
        self.scratch = tempfile.mkdtemp()
        os.mkdir(self.scratch + "/runtime", 0o700)
        if config:
            os.makedirs(self.scratch + "/config/oranger")
            with open(self.scratch + "/config/oranger/oranger.lua", "w") as file:
                file.write(config)
        self.env = dict(os.environ, XDG_RUNTIME_DIR=self.scratch + "/runtime",
                        XDG_CONFIG_HOME=self.scratch + "/config", ORANGERDIR=self.scratch + "/oranger",
                        WLR_BACKENDS="headless", WLR_RENDERER=renderer)
        self.path = self.scratch + "/oranger/kipp"
        self.windows = []
        self.process = subprocess.Popen([os.path.abspath(binary)], env=self.env, stderr=subprocess.DEVNULL)
        for _ in range(50):
            if os.path.exists(self.path):
                break
            time.sleep(0.1)
        self.reader = self.connect()
        self.greeting = self.lines()
        self.display = next(line[1] for line in self.greeting if line[0] == "display")
        self.counter = 0

    def connect(self, path=None):
        reader = socket.socket(socket.AF_UNIX)
        reader.connect(path or self.path)
        reader.settimeout(0.7)
        return reader

    def lines(self, reader=None):
        data = b""
        try:
            while chunk := (reader or self.reader).recv(65536):
                data += chunk
        except socket.timeout:
            pass
        return [line.split("\t") for line in data.decode().splitlines()]

    def window(self, app, command=()):
        """Opens foot as app, running command; returns its window id, or None if no win fact names it."""
        return self.open(app, ["foot", "-a", app, *command])

    def open(self, app, command):
        """Runs command, which opens a window as app; returns its window id, or None if no win fact names it."""
        self.windows.append(subprocess.Popen(command, env=dict(self.env, WAYLAND_DISPLAY=self.display),
                                             stderr=subprocess.DEVNULL))
        for _ in range(10):
            for line in self.lines():
                if line[0] == "win" and f"app={app}" in line:
                    return line[1]
        return None

    def step(self, text):
        """Runs one step; returns its answer line and every line before it."""
        self.counter += 1
        reference = f"t{self.counter}"
        self.reader.sendall(f"WM_LINE\tref={reference}\tstep={text}\n".encode())
        stream = self.lines()
        answer = next((line for line in stream if f"ref={reference}" in line), None)
        return answer, stream

    def close(self):
        for window in self.windows:
            window.terminate()
        self.process.terminate()
        self.process.wait()
        shutil.rmtree(self.scratch)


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


failures = 0


def fields_helper():
    """Builds libsc2fields and tests/sc2_fields/helper; returns the helper's path."""
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    helper = os.path.join(tempfile.mkdtemp(), "helper")
    subprocess.run([os.path.join(root, "libsc2fields", "build.sh")], check=True)
    subprocess.run(["odin", "build", os.path.join(root, "tests", "sc2_fields", "helper"), "-out:" + helper], check=True)
    return helper


def check(condition, requirement):
    global failures
    print(("ok   " if condition else "FAIL ") + requirement)
    failures += not condition
