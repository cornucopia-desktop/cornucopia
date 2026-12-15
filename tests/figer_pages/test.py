#!/usr/bin/env python3
"""A figer page that does not fit its record stops the build, and the message names the .page file and
line (figer/ws.md decision 10). Usage: test.py. Needs odin, and ../build.sh run once."""
import os, shutil, subprocess, sys, tempfile

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

root = os.path.abspath(os.path.join(here, "..", ".."))
scratch = tempfile.mkdtemp()
# (hole figer-pages-test-links :tags (figer test) :sev gap) only libs and vendor are linked; figer/build.sh runs ../tools/notices.sh and wants LICENSE, so it stops and 3 checks fail.
for name in os.listdir(root):
    if name in ("libs", "vendor"):
        os.symlink(os.path.join(root, name), os.path.join(scratch, name))
figer = os.path.join(scratch, "figer")
shutil.copytree(os.path.join(root, "figer"), figer, ignore=shutil.ignore_patterns("build", "vendor", "pages.odin"))
source = os.path.join(figer, "src")
with open(os.path.join(source, "bad.odin"), "w") as file:
    file.write("package figer\nBad :: struct {\n    mute: int,\n}\n")


def build(page):
    """build.sh's output with bad.page holding page."""
    with open(os.path.join(source, "pages", "bad.page"), "w") as file:
        file.write(page)
    run = subprocess.run([os.path.join(figer, "build.sh")], capture_output=True, text=True)
    return run.returncode, run.stdout + run.stderr


code, output = build("(page\n  (toggle :name mute))\n")
check(code != 0 and "bad.page:2: Bad.mute is not a bool" in output, "a field of the wrong type stops the build at its line")
code, output = build("(page\n  (gap)\n  (level :name volume :limit 150))\n")
check(code != 0 and "bad.page:3: Bad has no field volume" in output, "a name the record lacks stops the build at its line")
code, output = build("(page\n  (toggle :nam mute))\n")
check(code != 0 and "bad.page:2: toggle takes no :nam" in output, "a key the kind does not take stops the build at its line")
code, output = build("(page\n  (toggle :name mute)\n")
check(code != 0 and "bad.page:1: this ( is never closed" in output, "a bad form stops the build at its line")
with open(os.path.join(source, "bad.odin"), "w") as file:
    file.write("package figer\nBad :: struct {\n    mute: bool,\n}\n")
code, output = build("(page\n  (toggle :name mute :label \"Mute\"))\n")
check(code == 0, "a page that fits its record builds")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
