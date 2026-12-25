#!/usr/bin/env python3
"""libraster and the shared thumbnail cache, as the freedesktop thumbnail spec has it: thumbnails it
makes are ones other programs take, and it takes theirs, never one smaller than asked. Thumbnails are made from many threads at
once, and a pipe named as an image is never opened. A tray application's own icon folder gives
its icons, a file in it or a theme's folder under it of the size asked for. An app id gives the icon
its desktop entry names. Usage: test.py. Needs odin."""
import hashlib, io, json, math, os, shutil, struct, subprocess, sys, tempfile, urllib.parse, zipfile, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
cache = scratch + "/cache"
os.makedirs(scratch + "/data/mime")
with open(scratch + "/data/mime/globs2", "w") as file:
    file.write("50:image/png:*.png\n")

helper = scratch + "/helper"
subprocess.run([f"{repository}/libs/libraster/build.sh"], check=True)
subprocess.run([f"{repository}/libs/libraster/models/build.sh"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/libraster/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)
environment = dict(os.environ, HOME=scratch, XDG_CACHE_HOME=cache, XDG_DATA_HOME=scratch + "/data",
                   XDG_DATA_DIRS=scratch + "/none")


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png(width, height, text=()):
    rows = b"".join(b"\0" + bytes([200, 100, 50, 255]) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) +
            b"".join(chunk(b"tEXt", key.encode() + b"\0" + value.encode()) for key, value in text) +
            chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def stored_facts(path):
    """A stored PNG's (width, height), its tEXt as a dict, and whether every chunk's CRC is right."""
    bytes = open(path, "rb").read() if os.path.exists(path) else b""
    size, text, crcs_right, at = None, {}, bool(bytes), 8
    while at + 12 <= len(bytes):
        length, = struct.unpack(">I", bytes[at:at + 4])
        kind, data = bytes[at + 4:at + 8], bytes[at + 8:at + 8 + length]
        crcs_right &= struct.unpack(">I", bytes[at + 8 + length:at + 12 + length])[0] == zlib.crc32(kind + data)
        if kind == b"IHDR":
            size = struct.unpack(">II", data[:8])
        if kind == b"tEXt":
            key, value = data.split(b"\0", 1)
            text[key.decode()] = value.decode()
        at += 12 + length
    return size, text, crcs_right


def thumbnail(path, folder="normal"):
    uri = "file://" + urllib.parse.quote(path)
    return uri, f"{cache}/thumbnails/{folder}/{hashlib.md5(uri.encode()).hexdigest()}.png"


def found(*arguments):
    result = subprocess.run([helper, *arguments], env=environment, capture_output=True, text=True)
    return result.stdout.split() if result.returncode == 0 else None


def by_path(path, size):
    return found("path", path, str(size))


def thumbnail_of(path, size):
    return found("thumbnail", path, str(size))


def write(path, bytes, mtime):
    with open(path, "wb") as file:
        file.write(bytes)
    os.utime(path, (mtime, mtime))


# A space and a non-ASCII letter, so the URI is escaped as GLib escapes it.
picture = scratch + "/a pic é.png"
write(picture, png(300, 200), 1700000000)
uri, stored = thumbnail(picture)
check(by_path(picture, 64) == ["64", "43"], "an image comes back fit inside the size asked for")
check(os.path.exists(stored), "the thumbnail is stored in normal/ under the md5 of the file's URI")
size, text, crcs_right = stored_facts(stored)
check(text.get("Thumb::URI") == uri and text.get("Thumb::MTime") == "1700000000",
      "the stored thumbnail carries Thumb::URI and Thumb::MTime")
check(crcs_right, "every chunk's CRC is right, so strict readers take it")
check(size == (128, 85), "the stored thumbnail is 128 on its long side")
check(os.path.exists(stored) and os.stat(stored).st_mode & 0o777 == 0o600, "the stored thumbnail is 0600")
if shutil.which("gio"):
    info = subprocess.run(["gio", "info", "-a", "thumbnail::*", picture], env=environment, capture_output=True,
                          text=True).stdout
    check(f"thumbnail::path: {stored}" in info and "thumbnail::is-valid: TRUE" in info, "GLib takes the thumbnail")
else:
    print("skip GLib takes the thumbnail: no gio")

write(picture, png(40, 30), 1700000100)
by_path(picture, 64)
size, text, _ = stored_facts(stored)
check(text.get("Thumb::MTime") == "1700000100", "a changed file gets a new thumbnail")
check(size == (40, 30), "a small image is not scaled up in the cache")

large = scratch + "/large.png"
write(large, png(800, 600), 1700000150)
thumbnail_of(large, 64)
check(thumbnail_of(large, 512) == ["512", "384"] and os.path.exists(thumbnail(large, "x-large")[1]),
      "a size past the cached thumbnail's makes a larger one, not the small one blurred up")

# Not an image, so only the cache can give it a picture; no icon theme here to fall back on.
document = scratch + "/notes.odt"
write(document, b"words", 1700000200)
uri, stored = thumbnail(document)
os.makedirs(os.path.dirname(stored), exist_ok=True)
write(stored, png(128, 64, [("Thumb::URI", uri), ("Thumb::MTime", "1700000200")]), 0)
check(by_path(document, 32) == ["32", "16"], "a thumbnail another program stored is taken")
write(stored, png(128, 64, [("Thumb::URI", uri), ("Thumb::MTime", "1600000000")]), 0)
check(by_path(document, 32) is None, "a thumbnail whose Thumb::MTime is not the file's is not taken")

check(thumbnail_of(document, 32) is None, "a thumbnail call gives no type icon for a file with no thumbnail")
check(found("type", "shot.PNG") == ["image/png"] and found("type", "notes") == ["application/octet-stream"],
      "a name's type comes from the globs, case ignored, else application/octet-stream")

# Many threads at once, on the same files too, as a thumbnail worker pool would.
pictures = []
for index in range(12):
    pictures.append(f"{scratch}/many {index % 4}.png")
    write(pictures[-1], png(200 + index % 4, 100), 1700000300)
def stack(count, size, images):
    return found("stack", str(count), str(size), str(images))


one = stack(1, 64, 1)
check(one is not None and one[:3] == ["64", "64", "ff0000ff"] and one[4] != "112233ff", "one file is its icon alone, with no badge")
three = stack(3, 64, 3)
check(three is not None and three[2] == "ff0000ff" and three[3] == "00ff00ff", "the first icon lies on top, the next under it")
check(three is not None and three[4] == "112233ff", "more than one file shows a badge at the corner")
many = stack(250000, 64, 3)
check(many is not None and many[4] == "112233ff", "a count past what the badge shows still draws one")
check(stack(5, 16, 1) is not None and stack(100000, 16, 3) is not None, "the smallest stack still fits its badge")
refused = [stack(1, 64, 0), stack(2, 64, 3), stack(3, 8, 3), stack(3, 4096, 3), stack(-1, 64, 1)]
check(all(answer is None for answer in refused), "no image, fewer files than images, and sizes out of range are refused")

answers = subprocess.run([helper, "threads", "32", *pictures], env=environment, capture_output=True, text=True,
                         timeout=60).stdout.splitlines()
check(len(answers) == 12 and all(answer.split()[0] == "32" for answer in answers),
      "thumbnails made from many threads at once each come back")
check(all(stored_facts(thumbnail(picture)[1])[2] for picture in pictures),
      "each thumbnail stored while other threads write the same one is whole")

# A reader on a pipe would wait forever for a writer.
pipe = scratch + "/pipe.png"
os.mkfifo(pipe)
try:
    blocked = subprocess.run([helper, "thumbnail", pipe, "32"], env=environment, capture_output=True,
                             timeout=10).returncode == 0
except subprocess.TimeoutExpired:
    blocked = True
check(not blocked, "a pipe named as an image gets no thumbnail and is never read")

# DDS: a texture's first image, from its block compressed or masked pixels; anything else is refused.
def dds(width, height, flags, code=b"\0\0\0\0", bits=0, masks=(0, 0, 0, 0), dx10=None, data=b""):
    header = (b"DDS " + struct.pack("<7I", 124, 0x1007, height, width, 0, 0, 1) + b"\0" * 44 +
              struct.pack("<2I4s5I", 32, flags, code, bits, *masks) + struct.pack("<5I", 0x1000, 0, 0, 0, 0))
    if dx10 is not None:
        header += struct.pack("<5I", dx10, 3, 0, 1, 0)
    return header + data


FOUR_CHARACTER_CODE, RGB, ALPHA_PIXELS, LUMINANCE = 0x4, 0x40, 0x1, 0x20000
red_block = struct.pack("<HHI", 0xF800, 0xF800, 0)  # BC1: both ends red, every pixel the first
green_half_block = bytes([128, 128, 0, 0, 0, 0, 0, 0]) + struct.pack("<HHI", 0x07E0, 0x07E0, 0)  # BC3
textures = scratch + "/textures"
os.makedirs(textures)
kinds = {
    "bc1": dds(8, 4, FOUR_CHARACTER_CODE, b"DXT1", data=red_block * 2),
    "bc3": dds(4, 4, FOUR_CHARACTER_CODE, b"DXT5", data=green_half_block),
    "odd": dds(5, 3, FOUR_CHARACTER_CODE, b"DXT1", data=red_block * 2),
    "argb": dds(2, 1, RGB | ALPHA_PIXELS, bits=32, masks=(0xFF0000, 0xFF00, 0xFF, 0xFF000000),
                data=bytes([0x30, 0x20, 0x10, 0xFF]) * 2),
    "gray": dds(1, 1, LUMINANCE, bits=8, masks=(0xFF, 0, 0, 0), data=bytes([0x80])),
    "dx10": dds(1, 1, FOUR_CHARACTER_CODE, b"DX10", dx10=28, data=bytes([1, 2, 3, 4])),
    "dx10 bc1": dds(4, 4, FOUR_CHARACTER_CODE, b"DX10", dx10=71, data=red_block),
}
for name, contents in kinds.items():
    write(f"{textures}/{name}.dds", contents, 0)


def whole(name, column=0, row=0, how="file"):
    return found(how, f"{textures}/{name}.dds", str(column), str(row))


check(whole("bc1", 7, 3) == ["8", "4", "ff0000ff"] and whole("dx10 bc1", 3, 3) == ["4", "4", "ff0000ff"],
      "a DXT1 texture opens at its size, in its colors, by its code or its DXGI format")
check(whole("bc3") == ["4", "4", "00ff0080"], "a DXT5 texture keeps its alpha")
check(whole("odd", 4, 2) == ["5", "3", "ff0000ff"], "a size that is no multiple of 4 is cut from its blocks")
check(whole("argb", 1) == ["2", "1", "102030ff"] and whole("gray") == ["1", "1", "808080ff"] and
      whole("dx10") == ["1", "1", "01020304"], "pixels by masks, luminance and DXGI's RGBA come out as RGBA")
check(whole("bc1", 7, 3, "memory") == ["8", "4", "ff0000ff"], "a texture's bytes open as its file does")

with open(scratch + "/data/mime/globs2", "a") as file:
    file.write("50:image/x-dds:*.dds\n")
check(thumbnail_of(f"{textures}/bc1.dds", 64) == ["64", "32"] and
      stored_facts(thumbnail(f"{textures}/bc1.dds")[1])[0] == (8, 4),
      "a texture gets a thumbnail, not scaled up in the cache")

whole_bc1 = kinds["bc1"]
hostile = {
    "empty": b"",
    "cut header": whole_bc1[:100],
    "cut data": whole_bc1[:-1],
    "cut dx10 header": kinds["dx10"][:140],
    "no width": dds(0, 4, FOUR_CHARACTER_CODE, b"DXT1", data=red_block),
    "too wide": dds(16385, 4, FOUR_CHARACTER_CODE, b"DXT1", data=red_block),
    "too many pixels": dds(16384, 16384, FOUR_CHARACTER_CODE, b"DXT1", data=red_block),
    "unknown code": dds(4, 4, FOUR_CHARACTER_CODE, b"ABCD", data=red_block),
    "unknown format": dds(4, 4, FOUR_CHARACTER_CODE, b"DX10", dx10=2, data=red_block * 4),
    "odd bits": dds(1, 1, RGB, bits=7, masks=(0x7F, 0, 0, 0), data=b"\1"),
    "no pixel format": dds(1, 1, 0, bits=32, masks=(0xFF, 0, 0, 0), data=b"\1\2\3\4"),
    "wrong magic": b"DDT " + whole_bc1[4:],
}
answers = {}
for name, contents in hostile.items():
    write(f"{textures}/{name}.dds", contents, 0)
    for how in ("file", "memory"):
        result = subprocess.run([helper, how, f"{textures}/{name}.dds", "0", "0"], env=environment, capture_output=True)
        answers[name, how] = result.returncode
check(all(code == 1 for code in answers.values()),
      "empty, cut, too large, unknown and malformed textures are refused, from a file and from bytes")

# A tray icon's IconThemePath: Electron's hold the files themselves; others a theme's folders.
os.makedirs(scratch + "/data/icons/hicolor")
with open(scratch + "/data/icons/hicolor/index.theme", "w") as file:
    file.write("[Icon Theme]\nName=Hicolor\nDirectories=16x16/apps,48x48/apps\n\n"
               "[16x16/apps]\nSize=16\nType=Fixed\n\n[48x48/apps]\nSize=48\nType=Fixed\n")
application = scratch + "/application icons"
for folder, width, height in (("16x16/apps", 16, 8), ("48x48/apps", 48, 48)):
    os.makedirs(f"{application}/hicolor/{folder}")
    write(f"{application}/hicolor/{folder}/themed.png", png(width, height), 0)
write(application + "/flat.png", png(22, 22), 0)
check(found("name-in", application, "flat", "16") == ["16", "16"], "a file in the application's folder is its icon")
check(found("name-in", application, "themed", "16") == ["16", "8"] and found("name-in", application, "themed", "48") == ["48", "48"],
      "a theme's folders under the application's folder give the icon of the size asked for")

# An app's window shows the icon its desktop entry names, found by the window's app id.
applications, scalable = scratch + "/data/applications", scratch + "/data/icons/hicolor/scalable/apps"
os.makedirs(applications)
os.makedirs(scalable)
with open(scratch + "/data/icons/hicolor/index.theme", "w") as file:
    # As long a list as hicolor 0.18's, which names scalable/apps after 11 KB.
    others = "".join(f"{size}x{size}/actions," for size in range(1000, 2000))
    file.write(f"[Icon Theme]\nName=Hicolor\nDirectories={others}scalable/apps\n\n"
               "[scalable/apps]\nSize=128\nMinSize=8\nMaxSize=512\nType=Scalable\n")
for app, logo in (("pearuser", "pear"), ("pome", "apple")):
    shutil.copy(f"{repository}/{app}/src/{app}.desktop", applications)
    shutil.copy(f"{repository}/assets/{logo}-logo.svg", f"{scalable}/{app}.svg")
    check(found("app", app, "48") == ["48", "48"], f"{app}'s app id gives its logo")

# 3D models: a file a slicer or a scanner wrote opens; anything else is refused, never read past its caps.
models = scratch + "/models"
os.makedirs(models)


def binary_stl(triangles, count=None):
    facets = b"".join(struct.pack("<3f", 0, 0, 1) + struct.pack("<9f", *corners) + b"\0\0" for corners in triangles)
    return b"\0" * 80 + struct.pack("<I", len(triangles) if count is None else count) + facets


def text_stl(*solids):
    facet = "facet normal 0 0 1\n outer loop\n  vertex {} {} {}\n  vertex 1 0 0\n  vertex 0 1 0\n endloop\nendfacet\n"
    return "".join(f"solid {name}\n" + "".join(facet.format(*corner) for corner in corners) + f"endsolid {name}\n"
                   for name, corners in solids).encode()


def model(name, contents):
    path = f"{models}/{name}"
    if contents is not None:
        write(path, contents, 0)
    result = subprocess.run([helper, "model", path], env=environment, capture_output=True, text=True, timeout=30)
    if result.returncode not in (0, 1):
        crashed.append(name)
    return result.stdout.strip() if result.returncode == 0 else None


crashed = []  # a reader that panics aborts the program that opened the model


square = [(0, 0, 0, 1, 0, 0, 0, 1, 0), (1, 0, 0, 1, 1, 0, 0, 1, 0)]
check(model("square.stl", binary_stl(square)) == "2", "a binary STL opens with every triangle")
check(model("loud.STL", binary_stl(square)) == "2", "the extension is taken in any case")
check(model("solid.stl", b"solid" + binary_stl(square)[5:]) == "2", "a binary STL whose header starts with solid is still binary")
check(model("text.stl", text_stl(("part", [(0, 0, 0)]))) == "1", "a text STL opens")
check(model("two.stl", text_stl(("one", [(0, 0, 0)]), ("two", [(0, 0, 1), (0, 0, 2)]))) == "3", "a text STL's every solid is read")
check(model("tidy.stl", b"  solid\r\n" + text_stl(("", [(1e-3, -2.5e2, 0)]))[6:].replace(b"\n", b"\r\n")) == "1",
      "CRLF lines, an unnamed solid and exponents are read")
def three_mf(model_xml):
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as files:
        files.writestr("[Content_Types].xml", '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
                       '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
                       '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>')
        files.writestr("_rels/.rels", '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                       '<Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>')
        files.writestr("3D/3dmodel.model", model_xml)
    return archive.getvalue()


def glb(triangle_count):
    positions = struct.pack("<9f", 0, 0, 0, 1, 0, 0, 0, 1, 0)
    indices = struct.pack(f"<{triangle_count * 3}H", *([0, 1, 2] * triangle_count))
    binary = positions + indices + b"\0" * (-len(indices) % 4)
    document = {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
                "buffers": [{"byteLength": len(binary)}],
                "bufferViews": [{"buffer": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": len(indices)}],
                "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0]},
                              {"bufferView": 1, "componentType": 5123, "count": triangle_count * 3, "type": "SCALAR"}]}
    data = json.dumps(document).encode()
    data += b" " * (-len(data) % 4)
    chunks = struct.pack("<I4s", len(data), b"JSON") + data + struct.pack("<I4s", len(binary), b"BIN\0") + binary
    return struct.pack("<4sII", b"glTF", 2, 12 + len(chunks)) + chunks


three_mf_mesh = ('<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">'
                 '<resources><object id="1" type="model"><mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/>'
                 '<vertex x="0" y="1" z="0"/><vertex x="1" y="1" z="0"/></vertices><triangles><triangle v1="0" v2="1" v3="2"/>'
                 '<triangle v1="1" v2="3" v3="2"/></triangles></mesh></object></resources><build><item objectid="1"/></build></model>')
amf_mesh = ('<?xml version="1.0"?><amf unit="millimeter"><object id="0"><mesh><vertices>' +
            "".join(f"<vertex><coordinates><x>{x}</x><y>{y}</y><z>0</z></coordinates></vertex>" for x, y in ((0, 0), (1, 0), (0, 1))) +
            '</vertices><volume><triangle><v1>0</v1><v2>1</v2><v3>2</v3></triangle></volume></mesh></object></amf>')
ply_mesh = "ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\n" \
           "element face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n1 1 0\n0 1 0\n4 0 1 2 3\n"
check(model("quad.obj", b"v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4\n") == "2", "an OBJ opens, a quad as two triangles")
check(model("quad.ply", ply_mesh.encode()) == "2", "a PLY opens")
check(model("square.3mf", three_mf(three_mf_mesh)) == "2", "a 3MF opens")
check(model("triangle.amf", amf_mesh.encode()) == "1", "an AMF opens")
check(model("triangle.glb", glb(1)) == "1", "a GLB opens")
check(model("references.obj", b"mtllib ../../secret.mtl\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n") == "1",
      "an OBJ's material library is never looked for, so it opens alone")
refused = {
    "empty.stl": b"",
    "spaces.stl": b" \n\t\n",
    "no facets.stl": binary_stl([]),
    "no facets text.stl": b"solid nothing\nendsolid nothing\n",
    "lying count.stl": binary_stl(square, count=3),
    "cut binary.stl": binary_stl(square)[:-7],
    "nan.stl": binary_stl([(0, 0, float("nan"), 1, 0, 0, 0, 1, 0)]),
    "infinite.stl": binary_stl([(0, 0, float("inf"), 1, 0, 0, 0, 1, 0)]),
    "far.stl": binary_stl([(0, 0, 2e9, 1, 0, 0, 0, 1, 0)]),
    "cut facet.stl": text_stl(("part", [(0, 0, 0)]))[:60],
    "two corners.stl": text_stl(("part", [(0, 0, 0)])).replace(b"  vertex 0 1 0\n", b""),
    "nan text.stl": text_stl(("part", [("nan", 0, 0)])),
    "inf text.stl": text_stl(("part", [("inf", 0, 0)])),
    "far text.stl": text_stl(("part", [("1e10", 0, 0)])),
    "word text.stl": text_stl(("part", [("zero", 0, 0)])),
    "unknown.fbx": b"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
    "far index.obj": b"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 9\n",
    "zero index.obj": b"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 0 1 2\n",
    "far index.ply": ply_mesh.replace("4 0 1 2 3", "3 0 1 9").encode(),
    "lying ply.ply": ply_mesh.replace("element vertex 4", "element vertex 400").encode(),
    "cut.3mf": three_mf(three_mf_mesh)[:200],
    "not a zip.3mf": b"PK\3\4" + b"\xff" * 64,
    "cut.glb": glb(1)[:-20],
    "far index.glb": glb(1).replace(struct.pack("<3H", 0, 1, 2), struct.pack("<3H", 0, 1, 9)),
    "nan.obj": b"v 0 0 nan\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
    "no extension": binary_stl(square),
}
answers = {name: model(name, contents) for name, contents in refused.items()}
check(model("far index.3mf", three_mf(three_mf_mesh.replace('v3="2"/></triangles>', 'v3="9"/></triangles>'))) in (None, "1"),
      "a triangle that names no vertex is dropped, or its model refused")
opened = [name for name, answer in answers.items() if answer is not None]
check(not opened, "empty, cut, NaN, infinite, far, malformed and unknown models are refused" +
      (": " + ", ".join(opened) + " opened" if opened else ""))
with open(f"{models}/huge.stl", "wb") as file:
    file.truncate(256 * 1024 * 1024 + 1)
check(model("huge.stl", None) is None, "a model past 256 MiB is refused before it is read")
with open(f"{models}/many.stl", "wb") as file:
    file.write(binary_stl([], count=4_000_001))
    file.truncate(84 + 50 * 4_000_001)
check(model("many.stl", None) is None, "a model past 4M triangles is refused")
os.makedirs(f"{models}/folder.stl")
check(model("folder.stl", None) is None, "a folder named as a model is refused")
os.mkfifo(f"{models}/pipe.stl")
try:
    blocked = model("pipe.stl", None) is not None
except subprocess.TimeoutExpired:
    blocked = True
check(not blocked, "a pipe named as a model is refused and never waited on")


def draw(name, size=64, azimuth=0.785, elevation=0.615, how="moving", chunk=1 << 40):
    result = subprocess.run([helper, "draw", f"{models}/{name}", str(size), str(azimuth), str(elevation), how, str(chunk)],
                            env=environment, capture_output=True, text=True, timeout=120)
    if result.returncode not in (0, 1):
        crashed.append("draw " + name)
    if result.returncode != 0:
        return None
    painted, border, partial, colors, gray, hash = result.stdout.split()
    return {"painted": int(painted), "border": int(border), "partial": int(partial), "colors": int(colors),
            "gray": gray == "1", "hash": hash}


def cube_corners():
    corners = [(x, y, z) for x in (0, 1) for y in (0, 1) for z in (0, 1)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    return [corners[a] + corners[b] + corners[c] for a, b, c, d in faces for a, b, c in ((a, b, c), (a, c, d))]


write(f"{models}/cube.stl", binary_stl(cube_corners()), 0)
home = draw("cube.stl")
check(home is not None and home["painted"] > 64 * 64 // 8 and home["border"] == 0, "a model is drawn whole, inside the view, at home")
turns = [draw("cube.stl", azimuth=azimuth, elevation=elevation) for azimuth in (0, 1, 2.5, 4, 5.5)
         for elevation in (-1.5, -0.7, 0, 0.7, 1.5)]
check(all(turn is not None and turn["painted"] > 0 and turn["border"] == 0 for turn in turns),
      "turned any way at home's scale, a model stays inside the view")
check(home is not None and home["gray"] and home["colors"] >= 3, "a white ink's faces are grays, each side to the light its own")
still = draw("cube.stl", how="still")
check(still is not None and still["partial"] > 0 and still["border"] == 0, "a still's edges are partly covered, smooth")
check(still is not None and home is not None and abs(still["painted"] - home["painted"]) <= home["painted"] // 10,
      "a still covers what the moving frame covers")
check(draw("cube.stl", how="still", chunk=1) == still and draw("cube.stl", how="still", chunk=5) == still,
      "a still drawn a few triangles at a time is the still drawn at once")
check(all(draw("cube.stl", size=size) is None for size in (0, -1, 4097)), "a size outside 1 to 4096 is refused")
check(draw("cube.stl", size=1) is not None, "a one pixel view is drawn")

# A dome finer than a moving frame draws whole: the moving one is cut down, its shape kept.
rings, segments = 260, 260
points = [[(math.sin(math.pi / 2 * ring / rings) * math.cos(2 * math.pi * segment / segments),
            math.cos(math.pi / 2 * ring / rings), math.sin(math.pi / 2 * ring / rings) * math.sin(2 * math.pi * segment / segments))
           for segment in range(segments)] for ring in range(rings + 1)]
dome = [points[ring][segment] + points[ring + 1][segment] + points[ring + 1][(segment + 1) % segments]
        for ring in range(rings) for segment in range(segments)]
dome += [points[ring][segment] + points[ring + 1][(segment + 1) % segments] + points[ring][(segment + 1) % segments]
         for ring in range(rings) for segment in range(segments)]
write(f"{models}/dome.stl", binary_stl(dome), 0)
moving, settled = draw("dome.stl", size=128), draw("dome.stl", size=128, how="still")
check(moving is not None and settled is not None and abs(moving["painted"] - settled["painted"]) <= settled["painted"] // 10,
      f"a model past 100k triangles moves cut down, its outline kept ({len(dome)} triangles)")

# A model's thumbnail: its home view, made by a thumbnail call alone, then shared as any other.
write(f"{models}/thumbnailed cube.stl", binary_stl(cube_corners()), 1700000200)
check(found("path", f"{models}/thumbnailed cube.stl", "64") is None,
      "by path alone, a model with no thumbnail stored is never read (oranger draws paths on its own thread)")
check(found("thumbnail", f"{models}/thumbnailed cube.stl", "64") == ["64", "64"], "a model's thumbnail is made, square")
uri, stored = thumbnail(f"{models}/thumbnailed cube.stl")
size, text, crcs_right = stored_facts(stored)
check(size == (128, 128) and text.get("Thumb::URI") == uri and text.get("Thumb::MTime") == "1700000200" and crcs_right,
      "a model's thumbnail is stored in the shared cache as the spec has it")
check(found("path", f"{models}/thumbnailed cube.stl", "64") == ["64", "64"], "once stored, a model's thumbnail is found by path too")
with open(f"{models}/large.stl", "wb") as file:
    file.write(binary_stl(cube_corners()))
    file.truncate(100 * 1000 * 1000 + 1)
check(found("thumbnail", f"{models}/large.stl", "64") is None and not os.path.exists(thumbnail(f"{models}/large.stl")[1]),
      "a model past 100 MB gets no thumbnail")
check(not crashed, "no model, however malformed, ends the program that opened it" +
      (": " + ", ".join(crashed) + " did" if crashed else ""))

sys.exit(1 if headless.failures else 0)
