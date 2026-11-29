"""Shared test helpers: check, the fields helper build, and oranger on headless outputs."""
import os, select, shutil, signal, socket, subprocess, tempfile, time


failures = 0


def fields_helper():
    """Builds libsc2fields and tests/sc2_fields/helper; returns the helper's path."""
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    helper = os.path.join(tempfile.mkdtemp(), "helper")
    subprocess.run([os.path.join(root, "figlibs", "libsc2fields", "build.sh")], check=True)
    subprocess.run(["odin", "build", os.path.join(root, "tests", "sc2_fields", "helper"), "-collection:figlibs=" + os.path.join(root, "figlibs"), "-out:" + helper], check=True)
    return helper


def pointer_helper():
    """Builds tests/tabs/point.c, a virtual pointer; returns its path."""
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tabs")
    folder = tempfile.mkdtemp()
    protocol = os.path.join(here, "wlr-virtual-pointer-unstable-v1.xml")
    subprocess.run(["wayland-scanner", "client-header", protocol, folder + "/wlr-virtual-pointer-unstable-v1-client-protocol.h"], check=True)
    subprocess.run(["wayland-scanner", "private-code", protocol, folder + "/protocol.c"], check=True)
    flags = subprocess.run(["pkg-config", "--cflags", "--libs", "wayland-client"], capture_output=True, text=True, check=True).stdout.split()
    subprocess.run(["cc", "-std=c11", "-I", folder, os.path.join(here, "point.c"), folder + "/protocol.c", *flags, "-o", folder + "/point"], check=True)
    return folder + "/point"


def check(condition, requirement):
    global failures
    print(("ok   " if condition else "FAIL ") + requirement)
    failures += not condition


class Oranger:
    """oranger on headless outputs, with its facts read from oranger.sock."""

    def __init__(self, binary, outputs, config=None, renderer="pixman"):
        """config: the text of oranger.conf to start with; None starts with none, so oranger writes its own.
        renderer: wlroots' renderer; sc2host needs gles2, as its Vulkan swapchain takes dmabufs."""
        self.scratch = tempfile.mkdtemp()
        runtime = self.scratch + "/runtime"
        os.mkdir(runtime, 0o700)
        self.environment = {key: value for key, value in os.environ.items()
                            if key not in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY")}
        self.environment.update(HOME=self.scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=self.scratch + "/config",
                                XDG_STATE_HOME=self.scratch + "/state",
                                WLR_BACKENDS="headless", WLR_RENDERER=renderer, WLR_HEADLESS_OUTPUTS=str(outputs))
        self.config = self.scratch + "/config/oranger/oranger.conf"
        self.log = self.scratch + "/stderr"  # what oranger and the clients it starts say
        self.outputs = outputs
        if config is not None:
            self.write_config(config)
        self.facts = {}
        self.events = []
        self.held = b""

        self.processes = []
        self.start([binary])
        for _ in range(50):
            if os.path.exists(runtime + "/oranger.sock"):
                break
            time.sleep(0.1)
        self.environment["WAYLAND_DISPLAY"] = "wayland-0"
        self.connection = socket.socket(socket.AF_UNIX)
        self.connection.connect(runtime + "/oranger.sock")

    def write_config(self, text):
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w") as file:
            file.write(text)

    def type(self, *arguments):
        """Keys through the virtual keyboard: wtype's arguments, like -M logo 3 -m logo."""
        subprocess.run(["wtype", *arguments], env=self.environment, check=True)

    def point(self, helper, *arguments):
        """The virtual pointer to x, y, the desktop taken as 1920 by 1080 per output side by side; then click,
        right (click), wheel, or drag or right-drag to a second x, y."""
        subprocess.run([helper, str(1920 * self.outputs), "1080", *map(str, arguments)], env=self.environment)

    def start(self, command):
        with open(self.log, "a") as log:
            self.processes.append(subprocess.Popen(command, env=self.environment, stdin=subprocess.DEVNULL,
                                                   stdout=subprocess.DEVNULL, stderr=log,
                                                   start_new_session=True))

    def read(self, seconds):
        """Applies every retain and delete that arrives within seconds; keeps each publish in events."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            if not select.select([self.connection], [], [], 0.05)[0]:
                continue
            self.held += self.connection.recv(65536)
            while b"\n" in self.held:
                line, _, self.held = self.held.partition(b"\n")
                fields = line.decode().split("\t")
                if fields[0] == "retain":
                    self.facts[fields[1]] = "\t".join(fields[2:])
                elif fields[0] == "delete":
                    self.facts.pop(fields[1], None)
                elif fields[0] == "publish":
                    self.events.append(fields[1:])

    def wait_for(self, wanted, gone=(), timeout=5):
        """True once every topic in wanted holds its payload and no topic in gone is held."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.read(0.1)
            if all(self.facts.get(topic) == payload for topic, payload in wanted.items()) \
                    and not any(topic in self.facts for topic in gone):
                return True
        print("     oranger holds:", self.facts)
        return False

    def publish(self, topic, *fields):
        self.connection.sendall(("\t".join(["publish", topic, *fields]) + "\n").encode())

    def stop(self):
        for process in self.processes:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        shutil.rmtree(self.scratch, ignore_errors=True)
