#!/usr/bin/env python3
"""libsc2ui's thumbnail workers: every path asked is answered once, a pipe named as an image is
answered with none instead of holding a worker, and closing while many are asked ends at once.
Usage: test.py. Needs odin and ../build.sh run once for the libs."""
import os, struct, subprocess, sys, tempfile, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libsc2ui_thumbnails/helper", f"-collection:libs={repository}/libs",
                "-out:" + helper], check=True)
environment = dict(os.environ, HOME=scratch, XDG_CACHE_HOME=scratch + "/cache", XDG_DATA_HOME=scratch + "/data",
                   XDG_DATA_DIRS=scratch + "/none")
os.makedirs(scratch + "/data/mime")
with open(scratch + "/data/mime/globs2", "w") as file:
    file.write("50:image/png:*.png\n")


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png(width, height):
    rows = b"".join(b"\0" + bytes([200, 100, 50, 255]) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def run(*words):
    """Its lines, or None when it does not end in time."""
    try:
        return subprocess.run([helper, *words], env=environment, capture_output=True, text=True,
                              timeout=30).stdout.splitlines()
    except subprocess.TimeoutExpired:
        return None


pictures = []
for index in range(40):
    pictures.append(f"{scratch}/shot {index}.png")
    with open(pictures[-1], "wb") as file:
        file.write(png(300, 150))
pipe = scratch + "/pipe.png"
os.mkfifo(pipe)
words = scratch + "/notes.txt"
open(words, "w").close()

lines = run("answers", "32", *pictures, pipe, words)
answers = {line.rsplit(" ", 2)[0] if not line.endswith(" none") else line[:-5]: line for line in lines or []}
check(lines is not None and len(lines) == 42 and len(answers) == 42, "every path asked is answered once")
check(all(answers.get(picture, "").endswith(" 32 16") for picture in pictures), "each image's thumbnail comes back")
check(answers.get(pipe, "").endswith(" none") and answers.get(words, "").endswith(" none"),
      "a pipe and a file with no thumbnail are answered with none")

many = [f"{scratch}/many {index}.png" for index in range(400)]
for path in many:
    with open(path, "wb") as file:
        file.write(png(600, 400))
check(run("close", "32", *many) == ["closed"], "closing with many asked ends")

sys.exit(1 if headless.failures else 0)
