#!/usr/bin/env python3
"""cornucopia's global look (decisions 11 and 31): the oranger.conf the DE ships, which the session writes to
~/.config/oranger/, takes its look from ~/.config/cornucopia/global.conf, and a missing one is no problem.
A standalone oranger's built-in config has the look written in, so global.conf does not reach it.
Usage: test.py oranger/build/oranger."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from headless import check
import headless

DE_CONFIG = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "oranger", "src", "oranger.conf")
SCHEME = "/no-such-scheme-by-the-global-test.yaml"  # oranger names a scheme it cannot read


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


def home_with(de_config, global_look):
    home = tempfile.mkdtemp()
    if de_config:
        os.makedirs(home + "/.config/oranger")
        shutil.copy(DE_CONFIG, home + "/.config/oranger/oranger.conf")
    if global_look:
        os.makedirs(home + "/.config/cornucopia")
        with open(home + "/.config/cornucopia/global.conf", "w") as file:
            file.write(f'(look :theme "{SCHEME}" :font "/x.ttf" :cells 18 :icons hicolor)\n')
    return home


said, problems = run(sys.argv[1], home_with(de_config=True, global_look=False))
check("global.conf" not in problems, "with the DE's config and no global.conf, the missing file is no problem")

said, problems = run(sys.argv[1], home_with(de_config=True, global_look=True))
check(SCHEME in problems, "with the DE's config, oranger takes its look from global.conf")

said, problems = run(sys.argv[1], home_with(de_config=False, global_look=True))
check(SCHEME not in problems, "a standalone oranger's built-in config does not take from global.conf")

sys.exit(1 if headless.failures else 0)
