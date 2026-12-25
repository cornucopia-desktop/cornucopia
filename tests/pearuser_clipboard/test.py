#!/usr/bin/env python3
"""Files copied, cut and pasted in pearuser's listings through the desktop's clipboard: other
programs can read what it puts there and it takes what they put there, a cut moves once, and a paste
overwrites nothing. Usage: test.py. Needs odin, cargo, and ../build.sh run once for the libs."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
version = open(f"{repository}/pearuser/VERSION").read().strip()
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_clipboard/helper", f"-collection:libs={repository}/libs", "-out:" + helper,
                f"-define:VERSION={version}"], check=True)
environment = dict(os.environ, XDG_CONFIG_HOME=scratch + "/config", HOME=scratch)

source, target = scratch + "/source", scratch + "/target"
NAMES = ["a", "ünï 100%.txt"]


def run(*lines):
    """Fresh source and target folders, the listing on source; each line's output."""
    for folder in (source, target):
        shutil.rmtree(folder, ignore_errors=True)
        os.mkdir(folder)
    for name in NAMES:
        with open(f"{source}/{name}", "w") as file:
            file.write(name)
    done = subprocess.run([helper, source, *lines], capture_output=True, text=True, env=environment, timeout=60)
    if done.returncode:
        print(done.stderr)
    return done.stdout.splitlines()


select, enter = f"select_paths a '{NAMES[1]}'", f"go_to {target}"

said = run(select, "copy_files", "clipboard", enter, "paste_files")
check(sorted(os.listdir(target)) == sorted(NAMES) and sorted(os.listdir(source)) == sorted(NAMES),
      "a copy and paste puts each selected file in the shown folder and keeps the first ones")
check(said[2] == f'"file://{source}/a\\r\\nfile://{source}/%C3%BCn%C3%AF%20100%25.txt\\r\\n"',
      "the clipboard holds the files as a text/uri-list")

said = run(select, "cut_files", enter, "paste_files")
check(sorted(os.listdir(target)) == sorted(NAMES) and os.listdir(source) == [], "a cut and paste moves the files")

run(select, "cut_files", f"offer:file://{source}/a\r\n", enter, "paste_files")
check(os.listdir(target) == ["a"] and sorted(os.listdir(source)) == sorted(NAMES),
      "files another program copied after a cut here are copied, not moved")

run("select_paths a", "cut_files", "copy_files", enter, "paste_files")
check(os.listdir(target) == ["a"] and "a" in os.listdir(source), "a copy after a cut of the same file does not move it")

run(f"offer:# from elsewhere\r\nfile://localhost{source}/a\r\n", enter, "paste_files")
check(os.listdir(target) == ["a"], "another program's list with a comment and a localhost address pastes")

said = run(f"offer:https://example.com/b\r\nfile://{source}/a\r\n", enter, "paste_files")
check(said[-1] == "no local files came from the clipboard" and os.listdir(target) == [],
      "a list with an address that is no local file pastes nothing, as a drop of it does")

said = run("select_paths a", "cut_files", "paste_files")
check("is there already" in said[-1] and os.path.exists(source + "/a"), "a paste onto a name already there is refused and loses nothing")

run("select_paths a", "cut_files", "paste_files", enter, "paste_files")
check(os.listdir(target) == ["a"] and "a" not in os.listdir(source), "a cut whose paste was refused still moves")

said = run("select_paths a", "cut_files", enter, "drop", "paste_files")
check(said[-1] == "no local files came from the clipboard" and os.path.exists(source + "/a") and os.listdir(target) == [],
      "a paste that a drop came before ends, and moves nothing")

run("select_paths a", "press:ctrl+x", enter, "press:ctrl+v")
check(os.listdir(target) == ["a"] and "a" not in os.listdir(source), "ctrl+x and ctrl+v move files in a listing")

run("select_paths a", "copy_files", enter, "typing", "press:ctrl+v")
check(os.listdir(target) == [], "ctrl+v while a field is typed in pastes no files")

for chord in ("ctrl+Delete", "ctrl+x"):
    left = run("open_tab a", "typing", f"press:{chord}", "select_all ; selection | say")[-1]
    check(left == "a", f"{chord} while a field is typed in leaves the shown text")
check(run("open_tab a", "press:ctrl+Delete", "select_all ; selection | say")[-1] == "", "ctrl+Delete with no field typed in edits the shown text")

said = run("paste_files")
check(said == ["no files on the clipboard"], "a paste with no files on the clipboard says so")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
