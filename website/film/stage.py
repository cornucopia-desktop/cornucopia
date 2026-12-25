"""cornucopia on a stage: the installed session, headless, in a home and a runtime folder of its own."""
import contextlib, os, shlex, shutil, signal, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
repo = os.path.join(here, "..", "..")
sys.path.insert(0, os.path.join(repo, "tests"))
import headless

WIDTH, HEIGHT, CELLS = 1280, 800, 24
HOME = "/home/cornucopia"
MONITOR = "HEADLESS-1"


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)
    os.chmod(path, mode)


def stubs(folder):
    """What would show where the film was made: the weather and the networks."""
    days = "".join(f"{time.strftime('%Y-%m-%d', time.gmtime(time.time() + 86400 * day))},{code},{high},{low}\n"
                   for day, (code, high, low) in enumerate([(2, 61, 48), (3, 63, 46), (80, 58, 45), (0, 66, 47)]))
    write(folder + "/cornucopia-weather", f"""#!/bin/sh
printf 'place\\t███████\\tF\\tmph\\n'
cat <<'CSV'
time,temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day
2026-12-25T00:00,59,56,74,6,2,1

time,weather_code,temperature_2m_max,temperature_2m_min
{days}CSV
""", 0o755)
    write(folder + "/nmcli", """#!/bin/sh
case "$*" in
monitor) exec sleep infinity ;;
"radio wifi") echo enabled ;;
*"wifi list"*) printf '%s\\n' '*:orchard:WPA2:88' ' :pear tree:WPA2:71' ' :fig leaf:WPA3:54' ' :horn of plenty::37' ;;
*"connection show"*) printf '%s\\n' 'orchard:802-11-wireless:wlan0' 'Wired connection 1:802-3-ethernet:' ;;
*device*) printf '%s\\n' 'wifi:orchard' 'ethernet:' ;;
esac
""", 0o755)


def hand_build(folder):
    """Builds hand.c; returns its path."""
    protocols = {"pointer": repo + "/tests/tabs/wlr-virtual-pointer-unstable-v1.xml",
                 "keyboard": repo + "/vendor/wlroots/protocol/virtual-keyboard-unstable-v1.xml"}
    sources = [here + "/hand.c"]
    for name, protocol in protocols.items():
        header = os.path.basename(protocol).replace(".xml", "-client-protocol.h")
        sources.append(f"{folder}/{name}.c")
        subprocess.run(["wayland-scanner", "client-header", protocol, f"{folder}/{header}"], check=True)
        subprocess.run(["wayland-scanner", "private-code", protocol, sources[-1]], check=True)
    flags = subprocess.run(["pkg-config", "--cflags", "--libs", "wayland-client", "xkbcommon"],
                           capture_output=True, text=True, check=True).stdout.split()
    subprocess.run(["cc", "-Wall", "-I", folder, *sources, *flags, "-o", folder + "/hand"], check=True)
    return folder + "/hand"


class Stage(headless.Oranger):
    def __init__(self, hand, fill_home):
        """hand: hand_build's; fill_home(home) puts the files on the stage."""
        self.props = tempfile.mkdtemp()
        home = self.props + "/home"
        stubs(self.props + "/bin")
        with open("/usr/share/cornucopia/global.conf") as file:
            look = file.read()
        write(home + "/.config/cornucopia/global.conf", look.replace(":cells 20", f":cells {CELLS}"))
        with open("/usr/share/cornucopia/oranger.conf") as file:
            write(home + "/.config/oranger/oranger.conf",
                  file.read() + f'\n(monitor :match "{MONITOR}" :mode "{WIDTH}x{HEIGHT}" :wallpaper orange-slices)\n')
        for service in ("pipewire", "pipewire-pulse", "wireplumber", "swayidle"):
            write(f"{home}/.config/cornucopia/service/{service}/down", "")
        write(home + "/.bashrc", "PS1='[\\u@\\h \\W]\\$ '\n")
        # off camera, commands start through this pipe, inside the sandbox
        write(home + "/.config/autostart/stage.desktop", "[Desktop Entry]\nType=Application\nName=stage\nExec=stage-helper\n")
        write(self.props + "/bin/stage-helper", """#!/bin/sh
mkfifo "$XDG_RUNTIME_DIR/stage"
while :; do while read -r line; do setsid -f sh -c "$line" >/dev/null 2>&1; done <"$XDG_RUNTIME_DIR/stage"; done
""", 0o755)
        fill_home(home)
        write(self.props + "/passwd", f"root:x:0:0::/root:/bin/sh\ncornucopia:x:{os.getuid()}:{os.getgid()}::{HOME}:/bin/bash\n")
        write(self.props + "/group", f"root:x:0:\ncornucopia:x:{os.getgid()}:\n")
        write(self.props + "/hostname", "void\n")

        runtime = f"/run/user/{os.getuid()}"
        box = ["bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--dev-bind", "/dev/dri", "/dev/dri", "--proc", "/proc",
               "--tmpfs", "/tmp", "--tmpfs", "/home", "--bind", home, HOME, "--tmpfs", "/run",
               "--ro-bind", self.props + "/passwd", "/etc/passwd", "--ro-bind", self.props + "/group", "/etc/group",
               "--ro-bind", self.props + "/hostname", "/etc/hostname",
               "--ro-bind", self.props + "/bin", "/usr/local/bin",
               "--unshare-pid", "--unshare-net", "--unshare-ipc", "--unshare-uts", "--hostname", "void",
               "--die-with-parent", "--clearenv", "--chdir", HOME]
        environment = dict(HOME=HOME, USER="cornucopia", LOGNAME="cornucopia", SHELL="/bin/bash", LANG="en_US.UTF-8", TERM="linux",
                           PATH="/usr/local/bin:/usr/bin", XDG_RUNTIME_DIR=runtime,
                           WLR_BACKENDS="headless", WLR_RENDERER="gles2", WLR_HEADLESS_OUTPUTS="1", MOZ_ENABLE_WAYLAND="1", MOZ_LEGACY_PROFILES="1")
        for name, value in environment.items():
            box += ["--setenv", name, value]
        # the runtime folder is Oranger's, known only once it starts this
        script = self.props + "/session"
        write(script, f'#!/bin/sh\nexec {shlex.join(box)} --bind "$XDG_RUNTIME_DIR" {runtime} cornucopia-session\n', 0o755)
        self.home = home
        super().__init__(script, outputs=1)
        self.hand = subprocess.Popen([hand, str(WIDTH), str(HEIGHT)], env=self.environment, text=True,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def run(self, command, seconds=2):
        pipe = self.environment["XDG_RUNTIME_DIR"] + "/stage"
        while not os.path.exists(pipe):
            time.sleep(0.05)
        with open(pipe, "w") as file:
            file.write(command + "\n")
        self.read(seconds)

    def order(self, line):
        self.hand.stdin.write(line + "\n")
        self.hand.stdin.flush()
        if self.hand.stdout.readline() != "ok\n":
            raise RuntimeError("the hand stopped at: " + line)

    def move(self, x, y, seconds=0.7):
        self.order(f"move {x} {y} {int(seconds * 1000)}")

    def click(self, x, y, seconds=0.7):
        self.move(x, y, seconds)
        time.sleep(0.12)
        self.order("down")
        time.sleep(0.07)
        self.order("up")

    def double_click(self, x, y, seconds=0.7):
        self.click(x, y, seconds)
        time.sleep(0.08)
        self.click(x, y, 0)

    def drag(self, start, end, seconds=1.2):
        self.move(*start)
        time.sleep(0.15)
        self.order("down")
        time.sleep(0.15)
        self.move(*end, seconds)
        time.sleep(0.2)
        self.order("up")

    def keys(self, chord):
        """a chord of xkb key names, like Super_L+Return or Alt_L+v"""
        self.order("chord " + chord)

    def write_text(self, text, milliseconds=60):
        """text to type; a newline at its end presses Return"""
        self.order(f"type {milliseconds} {text.rstrip(chr(10))}")
        if text.endswith("\n"):
            self.keys("Return")

    def picture(self, path, *area):
        subprocess.run(["grim", *area, path], env=self.environment, check=True)

    @contextlib.contextmanager
    def film(self, path):
        recorder = subprocess.Popen(["wf-recorder", "-y", "-r", "30", "-D", "-c", "libx264rgb",
                                     "-p", "preset=ultrafast", "-p", "crf=0", "-f", path],
                                    env=self.environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.8)
        yield
        time.sleep(0.8)
        recorder.send_signal(signal.SIGINT)
        if recorder.wait(20) != 0:
            raise RuntimeError("wf-recorder failed")

    def stop(self):
        self.hand.kill()
        super().stop()
        shutil.rmtree(self.props, ignore_errors=True)
