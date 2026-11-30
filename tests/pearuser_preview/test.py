#!/usr/bin/env python3
"""pearuser's preview panel: what the cursor rests on is read off the frame. A pipe, or a symlink to
one, is never waited on; a file with a 0 byte is not shown as text; a text file shows its head
alone; a file that cannot be read says why; a cursor moving fast lands on the last path only.
Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, struct, subprocess, sys, tempfile, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_preview/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)
environment = dict(os.environ, HOME=scratch, XDG_CACHE_HOME=scratch + "/cache", XDG_DATA_HOME=scratch + "/data",
                   XDG_DATA_DIRS=scratch + "/none")
os.makedirs(scratch + "/data/mime")
with open(scratch + "/data/mime/globs2", "w") as file:
    file.write("50:image/png:*.png\n50:text/plain:*.txt\n")


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png(width, height):
    rows = b"".join(b"\0" + bytes([200, 100, 50, 255]) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def run(*paths):
    """The helper's lines, or None when it does not end in time."""
    try:
        return subprocess.run([helper, *paths], env=environment, capture_output=True, text=True,
                              timeout=20).stdout.splitlines()
    except subprocess.TimeoutExpired:
        return None


files = scratch + "/files"
os.makedirs(files + "/folder/inner")
open(files + "/folder/a", "w").close()
with open(files + "/notes.txt", "w") as file:
    file.write("first line\n\tsecond\n")
with open(files + "/long.txt", "w") as file:
    file.write("x" * 100 + "\n" + "y" * 100000)
with open(files + "/binary", "wb") as file:
    file.write(b"ELF\0\1\2")
open(files + "/empty.txt", "w").close()
with open(files + "/picture.png", "wb") as file:
    file.write(png(300, 200))
with open(files + "/broken.png", "wb") as file:
    file.write(b"not a png")
os.mkfifo(files + "/pipe")
os.symlink(files + "/pipe", files + "/link to pipe.txt")
os.mkfifo(files + "/pipe.png")

check(run(files + "/folder") == ["folder 2", "shown " + files + "/folder"], "a folder shows its entries")
check(run(files + "/notes.txt") == ["text 19 first line", "shown " + files + "/notes.txt"], "a text file shows its head")
check(run(files + "/long.txt") == ["text 16384 " + "x" * 100, "shown " + files + "/long.txt"],
      "a long text file is read only as far as its head")
check(run(files + "/empty.txt") == ["text 0 ", "shown " + files + "/empty.txt"], "an empty file is empty text")
check(run(files + "/binary") == ["unshown", "shown " + files + "/binary"], "a file with a 0 byte is not text")
check(run(files + "/picture.png")[0] == "image 64x43", "an image shows its thumbnail, at the size asked")
check(run(files + "/broken.png") == ["unshown", "shown " + files + "/broken.png"], "an image that does not decode shows none")
for name in ("pipe", "link to pipe.txt", "pipe.png"):
    check(run(files + "/" + name) == ["unshown", "shown " + files + "/" + name], f"{name} is not waited on")
check(run(files + "/nowhere") == ["unreadable No such file or directory", "shown " + files + "/nowhere"],
      "a missing path says so")

locked = files + "/locked.txt"
open(locked, "w").close()
os.chmod(locked, 0)
if os.access(locked, os.R_OK):
    print("skip an unreadable file says why: running as root")
else:
    check(run(locked) == ["unreadable Permission denied", "shown " + locked], "an unreadable file says why")

many = [files + "/folder", files + "/notes.txt", files + "/picture.png"] * 20 + [files + "/binary"]
check(run(*many) == ["unshown", "shown " + files + "/binary"], "a cursor moving fast lands on the last path alone")

os.chmod(locked, 0o600)
subprocess.run(["rm", "-rf", scratch])
sys.exit(1 if headless.failures else 0)
