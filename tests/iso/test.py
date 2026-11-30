#!/usr/bin/env python3
"""cornucopia system's ISO boots into the session: tty1 starts it, and kippsrv relays oranger's facts.
Usage: test.py iso/out/cornucopia-void-DATE-x86_64.iso. rc.local finds the "check" share, writes its
verdict there and powers the machine off."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

share = tempfile.mkdtemp()
try:
    subprocess.run(["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-smp", "4", "-m", "4G",
                    "-vga", "std", "-display", "none", "-serial", f"file:{share}/serial.log",
                    "-virtfs", f"local,path={share},mount_tag=check,security_model=none",
                    "-cdrom", sys.argv[1], "-boot", "d"], timeout=300)
except subprocess.TimeoutExpired:
    pass


def read(name):
    try:
        with open(f"{share}/{name}") as file:
            return file.read()
    except FileNotFoundError:
        return ""


verdict = read("verdict").strip()
check(verdict == "ok", "the ISO boots into the session, and kippsrv relays oranger's tags")
if verdict != "ok":
    print(f"     verdict: {verdict or 'none (no power off within 5 minutes)'}; files in {share}")
    print(read("session.log")[-2000:])
sys.exit(1 if headless.failures else 0)
