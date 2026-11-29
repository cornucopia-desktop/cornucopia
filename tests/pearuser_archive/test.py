#!/usr/bin/env python3
"""pearuser's listing in an archive, through hatchzip: a zip and a tar.gz list as folders, folders
the archive only implies are listed, back and forward cross its edge, a file comes out whole, each
item's size comes through for the size warning, a folder and a selection across archives come out
whole for a copy, an archive extracts whole into a folder made for it without overwriting, and a
locked zip asks for its password. Usage:
test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import io, os, shutil, struct, subprocess, sys, tarfile, tempfile, zipfile, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_archive/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)


def locked_zip(path, name, data, password):
    """A stored zip of one file, under PKWARE's traditional encryption."""
    keys = [0x12345678, 0x23456789, 0x34567890]

    def crc_byte(crc, byte):
        return (crc >> 8) ^ crc_table[(crc ^ byte) & 0xFF]

    def update(plain):
        keys[0] = crc_byte(keys[0], plain)
        keys[1] = ((keys[1] + (keys[0] & 0xFF)) * 134775813 + 1) & 0xFFFFFFFF
        keys[2] = crc_byte(keys[2], keys[1] >> 24)

    for byte in password:
        update(byte)
    crc = zlib.crc32(data)
    sealed = bytearray()
    for plain in os.urandom(11) + bytes([crc >> 24]) + data:
        mask = (keys[2] | 2) & 0xFFFF
        sealed.append(plain ^ ((mask * (mask ^ 1)) >> 8) & 0xFF)
        update(plain)
    name = name.encode()
    fields = struct.pack("<HHHHHIII", 20, 1, 0, 0, 0, crc, len(sealed), len(data))
    local = b"PK\x03\x04" + fields + struct.pack("<HH", len(name), 0) + name
    central = b"PK\x01\x02" + struct.pack("<H", 20) + fields + struct.pack("<HHHHHII", len(name), 0, 0, 0, 0, 0, 0) + name
    end = b"PK\x05\x06" + struct.pack("<HHHHIIH", 0, 0, 1, 1, len(central), len(local) + len(sealed), 0)
    with open(path, "wb") as file:
        file.write(local + sealed + central + end)


crc_table = []
for index in range(256):
    value = index
    for _ in range(8):
        value = (value >> 1) ^ 0xEDB88320 if value & 1 else value >> 1
    crc_table.append(value)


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

os.makedirs(scratch + "/temp")
lines = run("extract-paths", scratch + "/temp", scratch + "/a.zip/docs", scratch + "/plain-first.txt", scratch + "/a.tar.gz/top.txt")
docs, top = lines[1], lines[3]
check(lines[0] == "ok" and lines[2] == scratch + "/plain-first.txt", "a path on disk is kept as it is")
check(open(docs + "/readme.txt", "rb").read() == b"read me" and open(docs + "/deep/x.txt", "rb").read() == b"x",
      "a folder inside an archive comes out with its whole tree")
check(open(top, "rb").read() == b"top" and os.path.dirname(top) != os.path.dirname(docs),
      "each archive's picks come out into a folder of their own")

into = scratch + "/unpacked/a"
check(run("extract-into", into, scratch + "/a.tar.gz") == ["ok", into + "/top.txt", into + "/docs"]
      and open(into + "/docs/deep/x.txt", "rb").read() == b"x", "an archive extracts whole into a folder made for it")
shutil.rmtree(into + "/docs")
check(run("extract-into", into, scratch + "/a.zip")[0].startswith("problem Failed") and not os.path.exists(into + "/docs"),
      "a name already there stops an extract before anything is written")
check(run("extract-into", scratch + "/unpacked/b", scratch + "/a.zip/docs/deep") == ["ok", scratch + "/unpacked/b/deep"],
      "a folder inside an archive extracts into the folder")

nested = scratch + "/unpacked/nested"
os.makedirs(nested + "/docs/deep")
with open(nested + "/docs/deep/x.txt", "w") as file:
    file.write("deeper, same name")
check(run("extract-into", nested, scratch + "/a.zip/docs/deep/x.txt") == ["ok", nested + "/x.txt"]
      and open(nested + "/x.txt", "rb").read() == b"x" and open(nested + "/docs/deep/x.txt").read() == "deeper, same name",
      "a nested pick comes out under its own name; one of that name deeper in the folder is no matter")
with open(nested + "/x.txt", "w") as file:
    file.write("there first")
check(run("extract-into", nested, scratch + "/a.zip/docs/deep/x.txt")[0].startswith("problem Failed")
      and open(nested + "/x.txt").read() == "there first", "a nested pick whose name is there already is stopped")

# hostile entries: names that climb out, absolute ones, and links to write through
outside = scratch + "/outside"
os.makedirs(outside)
with zipfile.ZipFile(scratch + "/climbing.zip", "w") as archive:
    archive.writestr("../climbed.txt", b"out")
    archive.writestr("inside/../../climbed-too.txt", b"out")
    archive.writestr(outside + "/absolute.txt", b"out")
    archive.writestr("kept.txt", b"kept")
with tarfile.open(scratch + "/linking.tar", "w") as archive:
    for name, target in (("link", "../outside"), ("absolute-link", outside)):
        info = tarfile.TarInfo(name)
        info.type, info.linkname = tarfile.SYMTYPE, target
        archive.addfile(info)
    for name in ("link/through.txt", "absolute-link/through-too.txt"):
        info = tarfile.TarInfo(name)
        info.size = 3
        archive.addfile(info, io.BytesIO(b"out"))


def everything_in_scratch():
    return sorted(os.path.join(root, name) for root, folders, names in os.walk(scratch) for name in names + folders)


for name in ("climbing.zip", "linking.tar"):
    target = scratch + "/unpacked/" + name
    before = set(everything_in_scratch())
    run("extract-into", target, scratch + "/" + name)
    escaped = [path for path in set(everything_in_scratch()) - before if not path.startswith(target + "/") and path != target]
    check(not escaped and not os.listdir(outside), f"{name}: nothing it holds is written outside the folder it extracts into")
    if escaped:
        print("     written outside:", escaped)

check(sorted(run("sizes", scratch + "/a.zip")) == ["1 docs/deep/x.txt", "3 top.txt", "7 docs/readme.txt"],
      "each item's size comes through")

locked = scratch + "/locked.zip"
locked_zip(locked, "secret.txt", b"hidden", b"right")
with zipfile.ZipFile(locked) as archive:
    assert archive.read("secret.txt", pwd=b"right") == b"hidden", "the test's own zip is sealed wrongly"
os.makedirs(scratch + "/out-locked")
check(run("extract", locked, "secret.txt", scratch + "/out-locked") == ["problem Password"], "a locked file asks for a password")
check(run("extract", locked, "secret.txt", scratch + "/out-locked", "wrong") == ["problem Wrong_Password"],
      "a wrong password is told apart")
check(run("extract-paths", scratch + "/out-locked", locked + "/secret.txt") == ["problem Password"],
      "a copy out of a locked archive with no password held asks for one")
check(run("extract", locked, "secret.txt", scratch + "/out-locked", "right") == ["ok"]
      and open(scratch + "/out-locked/secret.txt", "rb").read() == b"hidden", "the right password opens it")

with open(scratch + "/plain.txt", "w") as file:
    file.write("not an archive")
check(run("list", scratch + "/plain.txt") == ["problem Failed"], "a file that is no archive is refused")

sys.exit(1 if headless.failures else 0)
