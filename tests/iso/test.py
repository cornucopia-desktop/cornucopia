#!/usr/bin/env python3
"""cornucopia system's ISO boots into the session, and :install's program puts it on a disk that boots:
one VM erases a whole disk, another only one partition, at the same time.
Usage: test.py iso/out/cornucopia-test-void-DATE-x86_64.iso, from build-iso.sh --test. Its cornucopia-test
finds the "check" share, writes its verdicts there and powers the machine off."""
import hashlib, os, re, select, shutil, subprocess, sys, tempfile, threading, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

FIRMWARE = "/usr/share/edk2/x64"
MIB = 1 << 20
PASSWORD = "correct horse"
ESP_SIZE = 2048
ESP_START, KEPT_START, TARGET_START = 1, 2049, 2113  # MiB, on the partition VM's disk
scratch = tempfile.mkdtemp(dir=os.path.dirname(os.path.abspath(sys.argv[1])))  # on its disk: /tmp can be RAM


def machine(folder, *more):
    return ["qemu-system-x86_64", "-machine", "q35", "-enable-kvm", "-cpu", "host", "-smp", "4", "-m", "4G",
            "-drive", f"if=pflash,format=raw,readonly=on,file={FIRMWARE}/OVMF_CODE.4m.fd",
            "-drive", f"if=pflash,format=raw,file={folder}/efi-vars.fd",
            "-drive", f"file={folder}/disk.img,if=virtio,format=raw",
            "-vga", "std", "-display", "none", "-monitor", "none", *more]


def read(path):
    try:
        with open(path, errors="replace") as file:
            return file.read()
    except FileNotFoundError:
        return ""


def region(folder, start, length):
    with open(f"{folder}/disk.img", "rb") as disk:
        disk.seek(start)
        return hashlib.sha256(disk.read(length)).hexdigest()


def partitions_make(folder):
    """An ESP, a partition of another system, and the target."""
    layout = (f"label: gpt\nstart={ESP_START}MiB, size={ESP_SIZE}MiB, type=U\n"
              f"start={KEPT_START}MiB, size=64MiB, type=L\nstart={TARGET_START}MiB, type=L\n")
    subprocess.run(["sfdisk", "-q", f"{folder}/disk.img"], input=layout, text=True, check=True)
    # Made apart: with --offset, mkfs.vfat sizes the clusters for the whole image.
    subprocess.run(["mkfs.vfat", "-F", "32", "-C", f"{folder}/esp.img", str(ESP_SIZE * MIB // 1024)], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["dd", f"if={folder}/esp.img", f"of={folder}/disk.img", f"bs={MIB}", f"seek={ESP_START}", "conv=notrunc,sparse", "status=none"], check=True)
    with open(f"{folder}/disk.img", "r+b") as disk:
        disk.seek(KEPT_START * MIB)
        disk.write(os.urandom(64 * MIB))


class Serial:
    """The installed system's serial console."""

    def __init__(self, command):
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
        self.text = ""

    def wait(self, pattern, seconds):
        """The match once the console prints pattern, and drops the text up to it; None after seconds."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if found := re.search(pattern, self.text):
                self.text = self.text[found.end():]
                return found
            if select.select([self.process.stdout], [], [], 1)[0]:
                data = os.read(self.process.stdout.fileno(), 65536)
                if not data:
                    return None
                self.text += data.decode(errors="replace")
        return None

    def send(self, line):
        self.process.stdin.write(line.encode() + b"\n")

    def run(self, command, seconds=20):
        """command's output; its end is marked by text the typed line does not hold."""
        self.send(f"{command}; echo end''ed")
        found = self.wait(r"(?s)(.*?)ended", seconds)
        return found.group(1) if found else ""


def installed_boot(name, folder):
    serial = Serial(machine(folder, "-serial", "stdio"))
    try:
        unlocks = serial.wait(r"(?i)passphrase|password", 120)
        check(unlocks, f"{name}: the installed system asks for the disk's password")
        if not unlocks:
            print(serial.text[-2000:])
            return
        serial.send(PASSWORD)
        check(serial.wait(r"orchard login:", 120), f"{name}: it boots to a login under its own name")
        serial.send("ram")
        serial.wait(r"(?i)password:", 20)
        serial.send(PASSWORD)
        serial.wait(r"\$ ", 20)
        state = "/run/user/$(id -u)/kippsrv.state"
        up = serial.run(f"for i in $(seq 60); do grep -q 'status/oranger.*state=online' {state} && echo session-is-''up && break; sleep 1; done", 90)
        check("session-is-up" in up, f"{name}: the user's session starts on tty1, with kippsrv relaying oranger")
        check("live-is-gone" in serial.run("[ ! -e /usr/bin/cornucopia-install ] && [ ! -e /etc/default/live.conf ] && ! id cornucopia 2>/dev/null && echo live-is-''gone"),
              f"{name}: nothing of the live session is on the disk: no installer, no live user")
        check("root-is-asked" in serial.run("sudo -n true 2>/dev/null || echo root-is-''asked"), f"{name}: sudo asks the user's password")
        check("services-are-up" in serial.run("pgrep -x NetworkManager >/dev/null && echo services-are-''up"),
              f"{name}: NetworkManager runs")
        serial.run(f"echo '{PASSWORD}' | sudo -S touch /boot/vmlinuz-6.1.0_1 /boot/initramfs-6.1.0_1.img")
        serial.run("sudo xbps-reconfigure -f $(xbps-uhelper getpkgname $(xbps-query -o '/boot/vmlinuz-*' | cut -d: -f1))", 120)
        kernels = serial.run("sudo ls /boot; uname -r | sed 's/^/running-/'")
        running = re.search(r"running-([0-9]\S+)", kernels)
        check(running and f"vmlinuz-{running[1]}" in kernels and f"initramfs-{running[1]}.img" in kernels and "6.1.0_1" not in kernels,
              f"{name}: a kernel update removes the old kernel, and keeps the running one")
        serial.send(f"echo '{PASSWORD}' | sudo -S poweroff")
        try:
            serial.process.wait(60)
            off = True
        except subprocess.TimeoutExpired:
            off = False
        check(off, f"{name}: it powers off")
    finally:
        serial.process.kill()
        with open(f"{folder}/installed.log", "w") as file:
            file.write(serial.text)


def scenario(name, target, partitioned):
    folder = f"{scratch}/{name}"
    share = f"{folder}/check"
    os.makedirs(share)
    os.chmod(share, 0o777)
    shutil.copy(f"{FIRMWARE}/OVMF_VARS.4m.fd", f"{folder}/efi-vars.fd")
    with open(f"{folder}/disk.img", "wb") as disk:
        disk.truncate(32 << 30)
    if partitioned:
        partitions_make(folder)
    kept = region(folder, KEPT_START * MIB, 64 * MIB)
    esp_id = region(folder, ESP_START * MIB + 67, 4)
    with open(f"{share}/install", "w") as file:
        file.write(f"{target} ram orchard Europe/Berlin\n{PASSWORD}\n")
    try:
        subprocess.run(machine(folder, "-serial", f"file:{folder}/live.log", "-cdrom", sys.argv[1], "-boot", "d",
                               "-virtfs", f"local,path={share},mount_tag=check,security_model=none"), timeout=900)
    except subprocess.TimeoutExpired:
        pass
    verdict = read(f"{share}/verdict").strip()
    check(verdict == "ok", f"{name}: the ISO boots into the session, and kippsrv relays oranger's tags")
    if verdict != "ok":
        print(read(f"{share}/session.log")[-2000:])
    check(read(f"{share}/install.shown").strip() == "yes", f"{name}: the live session opens figer on :install")
    installed = read(f"{share}/install.status").strip() == "0"
    check(installed, f"{name}: cornucopia-install finishes")
    if partitioned:
        check(region(folder, KEPT_START * MIB, 64 * MIB) == kept, f"{name}: the other partition is as it was")
        check(region(folder, ESP_START * MIB + 67, 4) == esp_id, f"{name}: the shared ESP is not formatted")
    if installed:
        installed_boot(name, folder)
    else:
        print(read(f"{share}/install.error"), read(f"{share}/cornucopia-install.log")[-3000:], sep="\n")


runs = [threading.Thread(target=scenario, args=arguments) for arguments in
        [("disk", "/dev/vda", False), ("partition", "/dev/vda3", True)]]
for run in runs:
    run.start()
for run in runs:
    run.join()
if headless.failures:
    print("logs in", scratch)
else:
    shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
