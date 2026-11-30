#!/usr/bin/env python3
"""cornucopia's global look (decision 11): oranger's shipped config takes its look from
~/.config/cornucopia/global.conf. Without that file each value is the built-in global.conf's, said on
stdout, and the missing file is no problem; with it, nothing is said.
Usage: test.py oranger/build/oranger."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from headless import check
import headless

LOOK = ("theme", "font", "cells", "icons")


def run(binary, home):
    """oranger's stdout and stderr from a short start on a headless output."""
    runtime = tempfile.mkdtemp()
    environment = {key: value for key, value in os.environ.items() if key not in ("WAYLAND_DISPLAY", "DISPLAY")}
    environment.update(HOME=home, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=home + "/.config",
                       XDG_STATE_HOME=home + "/state", WLR_BACKENDS="headless", WLR_RENDERER="pixman")
    try:
        result = subprocess.run([binary], env=environment, stdin=subprocess.DEVNULL, capture_output=True,
                                text=True, timeout=2)
        return result.stdout, result.stderr
    except subprocess.TimeoutExpired as stopped:
        return (stopped.stdout or b"").decode(), (stopped.stderr or b"").decode()


home = tempfile.mkdtemp()
said, problems = run(sys.argv[1], home)
check(all(f"oranger: no :{key}," in said for key in LOOK),
      "with no global.conf, oranger says on stdout that each look value is built in")
check("global.conf" not in problems, "a from whose file is missing is no problem")

os.makedirs(home + "/.config/cornucopia")
with open(home + "/.config/cornucopia/global.conf", "w") as file:
    file.write('(look :theme "/usr/share/cornucopia/base16/nord.yaml" :font "/x.ttf" :cells 18 :icons hicolor)\n')
said, problems = run(sys.argv[1], home)
check(not any(f"oranger: no :{key}," in said for key in LOOK),
      "with a global.conf, oranger takes its look from it and says nothing")

sys.exit(1 if headless.failures else 0)
