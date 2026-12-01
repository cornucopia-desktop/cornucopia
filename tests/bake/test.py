#!/usr/bin/env python3
"""tools/bake: a from naming cornucopia's config home takes ROOT's copy. Inside a form it becomes the
value; standing alone it becomes that file's forms of its kind, once per file. Other froms, froms in
comments and text, and layout stay. A from it cannot resolve fails the bake and leaves no output.
Usage: test.py. Needs clang and vendor/forms."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
subprocess.run([f"{repository}/tools/bake/build.sh"], check=True)
bake = f"{repository}/tools/bake/build/bake"
root = tempfile.mkdtemp()
with open(root + "/global.conf", "w") as file:
    file.write('(look :font "/fonts/a \\"b\\".ttf" :cells 20 :icons Adwaita)\n(bind :keys "x")\n(bind :keys "y")\n')


def run(source):
    """bake's exit code and the folder it ran in."""
    folder = tempfile.mkdtemp()
    with open(folder + "/in.conf", "w") as file:
        file.write(source)
    return subprocess.run([bake, root, folder + "/in.conf", folder + "/out.conf"], capture_output=True).returncode, folder


def baked(source):
    """The output's text, or None when bake fails."""
    code, folder = run(source)
    return open(folder + "/out.conf").read() if code == 0 else None


def leaves_nothing(source):
    """bake fails, with neither output nor .partial left."""
    code, folder = run(source)
    return code != 0 and os.listdir(folder) == ["in.conf"]


check(baked('(look :cells (from "~/.config/cornucopia/global.conf" :cells))\n') == "(look :cells 20)\n",
      "a from inside a form becomes the value")
check(baked('(look :icons (from "/usr/share/cornucopia/global.conf" :icons))') == "(look :icons Adwaita)",
      "the shipped path resolves as the config home does")
check(baked('(look :font (from "~/.config/cornucopia/global.conf" :font))') == '(look :font "/fonts/a \\"b\\".ttf")',
      "text keeps its quotes and escapes")
check(baked('(from "~/.config/cornucopia/global.conf" :bind)\n(from "~/.config/cornucopia/global.conf" :bind)\n') ==
      '(bind :keys "x")\n(bind :keys "y")\n\n\n',
      "a from standing alone splices that kind's forms, once per file")
kept = '; (from "~/.config/cornucopia/global.conf" :nothing)\n(a :b "(from \\"x\\" :y)" :c (from "~/other.conf" :d))\n'
check(baked(kept) == kept, "froms in comments and text, and froms of other files, stay as they are")
check(leaves_nothing('(look :cells (from "~/.config/cornucopia/global.conf" :missing))'),
      "a key the file lacks fails, with no output")
check(leaves_nothing('(look :cells (from "~/.config/cornucopia/absent.conf" :cells))'),
      "a file ROOT lacks fails, with no output")
check(leaves_nothing('(look :cells (from "~/.config/cornucopia/global.conf" :cells'),
      "a from that never closes fails, with no output")
check(leaves_nothing('(look :cells (from "~/.config/cornucopia/global.conf"))'),
      "a from with no key fails, with no output")
check(leaves_nothing('(look :cells (from "~/.config/cornucopia/global.conf" cells))'),
      "a from whose key has no : fails, with no output")
check(baked("") == "", "an empty file bakes to an empty file")

sys.exit(1 if headless.failures else 0)
