#!/usr/bin/env python3
"""pearuser's listing in an archive, through hatchzip: a zip and a tar.gz list as folders, folders
the archive only implies are listed, back and forward cross its edge, and a file comes out whole. Usage:
test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import io, os, subprocess, sys, tarfile, tempfile, zipfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_archive/helper", "-out:" + helper], check=True)


def run(*words):
    """The helper's lines."""
    return subprocess.run([helper, *words], capture_output=True, text=True, check=True).stdout.splitlines()


# No folder entries: docs and docs/deep are only implied by the files' paths.
files = {"top.txt": b"top", "docs/readme.txt": b"read me", "docs/deep/x.txt": b"x"}
with zipfile.ZipFile(scratch + "/a.zip", "w") as archive:
    for name, data in files.items():
        archive.writestr(name, data)
with tarfile.open(scratch + "/a.tar.gz", "w:gz") as archive:
    for name, data in files.items():
        info = tarfile.TarInfo(name)
        info.size = len(data)
        archive.addfile(info, io.BytesIO(data))

for name in ("a.zip", "a.tar.gz"):
    path = scratch + "/" + name
    root = ["at " + path, "folder docs", "file top.txt"]
    check(run("list", path) == ["ok", *root], f"{name}: its root lists an implied folder as a folder, folders first")
    check(run("list", path, "docs") == ["ok", "at " + path + "/docs", "folder deep", "file readme.txt"],
          f"{name}: a folder inside lists what is right under it")
    lines = run("back-forward", path)
    out = lines[1 + len(root):lines.index("at " + path, 1 + len(root))]
    check(out[0] == "at " + scratch and "file " + name in out and lines[-len(root):] == root,
          f"{name}: back leaves it for its folder, and forward goes into it again")
    folder = f"{scratch}/out-{name}"
    os.makedirs(folder)
    check(run("extract", path, "docs/readme.txt", folder) == ["ok"] and open(folder + "/readme.txt", "rb").read() == b"read me",
          f"{name}: a file comes out whole, under its own name")

with open(scratch + "/plain.txt", "w") as file:
    file.write("not an archive")
check(run("list", scratch + "/plain.txt") == ["problem Failed"], "a file that is no archive is refused")

sys.exit(1 if headless.failures else 0)
