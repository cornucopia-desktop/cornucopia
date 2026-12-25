#!/usr/bin/env python3
"""The word a person reaches for, typed as a step's first word, offers the op they mean first, in
pearuser's and pome's command lines. PATH is empty, so only ops are ranked. Usage: test.py. Needs
odin, cargo, and ../build.sh run once for both apps."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

BOTH = {
    "def": "definition_at_caret",
    "refs": "references_at_caret",
    "rename": "rename_at_caret",
    "fmt": "format",
    "comment": "comment_toggle",
    "indent": "indent_lines",
    "cut": "cut_text",
    "diag": "diagnostics",
    "binds": "binds_pick",
}
MEANT = {
    "pearuser": BOTH | {
        "cut": "cut_files",
        "grep": "grep_pick",
        "open": "open_tab",
        "close": "close_tab",
        "goto": "go_to",
        "lua": "lua_edit",
    },
    "pome": BOTH | {
        "copy": "copy_text",
    },
}

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
version = open(f"{repository}/pearuser/VERSION").read().strip()
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/op_names/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)
environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config", PATH=scratch + "/no-programs")

for app, meant in MEANT.items():
    output = subprocess.run([helper, app, *meant], capture_output=True, text=True, timeout=30, env=environment, check=True).stdout
    for (word, op), line in zip(meant.items(), output.splitlines(), strict=True):
        offered = line.split()
        check(offered[:1] == [op], f"{app}: {word} offers {op} first, of {offered[:3]}")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
