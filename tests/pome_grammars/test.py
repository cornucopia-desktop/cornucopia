#!/usr/bin/env python3
"""pome's grammars: a file with none built says which op builds it, and is colored once it is built,
while open and when opened after; a language named by its extension is found first. Usage: test.py.
Needs odin, cc, git, the network (it fetches tree-sitter-json), and ../build.sh pome run once."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
version = open(f"{repository}/pome/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pome_grammars/helper", f"-collection:libs={repository}/libs",
                f"-collection:pear={repository}/pearuser/src", "-define:RASTER_MODELS_FROM_APP=true",
                f"-define:VERSION={version}", "-out:" + helper], check=True)
with open(scratch + "/a.json", "w") as file:
    file.write('{"one": 1}\n')


def run(query):
    environment = {key: value for key, value in os.environ.items() if key != "HELIX_RUNTIME"}
    environment.update(XDG_CONFIG_HOME=scratch + "/config", XDG_CACHE_HOME=scratch + "/cache", XDG_STATE_HOME=scratch + "/state")
    output = subprocess.run([helper, scratch + "/a.json", query], capture_output=True, text=True, timeout=120, env=environment, check=True).stdout
    return output.splitlines()


before, colored, built, colored_after, names = run("JSON")
check("show_grammars" in before and "json" in before and colored == "false", "a file whose grammar is not built names the op that builds it")
check(built == "built json" and colored_after == "true", "an open file is colored once its grammar is built")
check(names.split()[0] == "json" and "jsonnet" in names.split(), "the language named whole comes first, case aside")

opened, colored, *_ = run("json")
check(opened == "" and colored == "true", "a file opened after is colored at once")

names = run("webmanifest")[-1]
check(names.split() == ["json"], "an extension finds its language")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
