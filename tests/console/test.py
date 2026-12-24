#!/usr/bin/env python3
"""ttylock on a pty: what opens it, what it gives away, what it runs. Usage: test.py console/build/ttylock.
Needs user namespaces: a login file of the test's own stands in for PAM's, so no real password is used.
cryptsetup and login are the test's own too."""
import fcntl, os, pty, re, select, shutil, struct, subprocess, sys, tempfile, termios, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

PASSWORD = "oränge 1"
USER = os.environ.get("USER") or subprocess.check_output(["id", "-un"], text=True).strip()
binary = os.path.abspath(sys.argv[1])
scratch = tempfile.mkdtemp()


def script(name, text):
    with open(f"{scratch}/{name}", "w") as file:
        file.write("#!/bin/sh\n" + text)
    os.chmod(f"{scratch}/{name}", 0o755)
    return f"{scratch}/{name}"


verdict = script("verdict", f"""[ "$(tr -d '\\0')" = "{PASSWORD}" ]\n""")
with open(scratch + "/pam", "w") as file:
    # pam_succeed_if says "unknown user" and pam_deny "wrong password", as pam_unix does.
    file.write(f"auth requisite pam_succeed_if.so quiet uid >= 0\n"
               f"auth sufficient pam_exec.so quiet expose_authtok {verdict}\nauth required pam_deny.so\n")
script("login", f'echo "$@" > {scratch}/login.ran\n')
script("cryptsetup", f"""echo "$@" > {scratch}/cryptsetup.ran
password=$(cat)
[ "$password" = broken ] && echo "Device /dev/fake does not exist or access denied." >&2 && exit 4
[ "$password" = silent ] && exit 4
[ "$password" = "{PASSWORD}" ] || exit 2
""")


class Screen:
    def __init__(self, *arguments):
        inner = f'mount --bind {scratch}/pam /etc/pam.d/login && exec "$@"'
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self.process = subprocess.Popen(["unshare", "--map-current-user", "--keep-caps", "-m", "sh", "-c", inner, "sh", binary, *arguments],
                                        stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
                                        env={**os.environ, "PATH": f"{scratch}:{os.environ['PATH']}"})
        os.close(slave)
        self.text = ""

    def wait(self, pattern, timeout=8):
        """Whether pattern shows in what is painted from the last wait on."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            found = re.search(pattern, self.text)
            if found:
                self.text = self.text[found.end():]
                return True
            if select.select([self.master], [], [], 0.1)[0]:
                try:
                    self.text += os.read(self.master, 65536).decode(errors="replace")
                except OSError:
                    break
        return re.search(pattern, self.text) is not None

    def type(self, text):
        os.write(self.master, text.encode())

    def ended(self):
        try:
            return self.process.wait(8)
        except subprocess.TimeoutExpired:
            self.process.kill()
            return None


def ran(name):
    try:
        with open(f"{scratch}/{name}.ran") as file:
            return file.read().strip()
    except FileNotFoundError:
        return None


login = Screen("login")
check(login.wait(r" user "), "login asks for a user first")
login.type("n" * 40)
check(login.wait(r"n{32}") and "n" not in login.text, "a user name stops at the panel's width")
login.type("\x15nobody-here")
check(login.wait("nobody-here"), "the user shows as typed")
login.type("\r")
login.type("wrong\r")
check(login.wait("wrong password"), "an unknown user reads as a wrong password")
login.type("\x1b")
check(login.wait(r" user "), "Escape goes back to the user")
login.type(USER + "\r")
check(login.wait(USER), "the user is above the password")
login.type("secret")
check(login.wait("•" * 6) and "secret" not in login.text, "a password shows as dots")
login.type("\r")
check(login.wait("wrong password") and ran("login") is None, "a wrong password starts no login")
login.type("\x1b[A")  # an arrow types nothing
time.sleep(0.2)
login.type(PASSWORD + "\r")
check(login.ended() == 0 and ran("login") == f"-f {USER}", "the right one logs that user in")

disk = Screen("disk", "/dev/fake", "cryptroot", "--allow-discards")
check(disk.wait(r" disk "), "disk says whose password it asks")
disk.type("wrong\r")
check(disk.wait("wrong password"), "a wrong disk password asks again")
disk.type("broken\r")
check(disk.wait("Device /dev/fake does not exist") and disk.wait("or access denied"), "when cryptsetup cannot open the disk, its reason shows")
disk.type("silent\r")
check(disk.wait("the password check failed"), "without a reason, it still is no wrong password")
disk.type(PASSWORD + "\r")
check(disk.ended() == 0, "the right one opens the disk")
check(ran("cryptsetup") == "--allow-discards open --type luks --key-file - /dev/fake cryptroot", "cryptsetup gets the device, the name and the options")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
