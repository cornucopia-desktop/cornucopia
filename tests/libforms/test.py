#!/usr/bin/env python3
"""libforms' problem line, "PATH:LINE: what", against hostile paths: one too long for it is cut,
never written past, and a short one keeps its whole line. Built with ASan, so a write past the
problem's end fails here. Usage: test.py. Needs clang."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from headless import check
import headless

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
source = f"{repository}/figlibs/libforms/src"
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["clang", "-std=c23", "-D_GNU_SOURCE", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                "-I", source, f"{source}/forms.c", os.path.join(os.path.dirname(os.path.abspath(__file__)), "helper.c"),
                "-o", helper], check=True)
CAPACITY = 512


def problem(name, text):
    result = subprocess.run([helper, name, text], capture_output=True, text=True, timeout=30)
    return result.returncode, result.stdout.rstrip("\n"), result.stderr


code, said, errors = problem("/short.conf", "(button :run")
check(code == 0 and said.startswith("/short.conf:1: ") and len(said) > len("/short.conf:1: "),
      "a short path keeps its whole problem line, the path, the line and what")
for length in (CAPACITY - 20, CAPACITY - 4, CAPACITY - 1, CAPACITY, CAPACITY + 1, 4 * CAPACITY, 64 * CAPACITY):
    name = "/" + "p" * (length - 1)
    code, said, errors = problem(name, "(button :run")
    check(code == 0 and "ERROR" not in errors and len(said.encode()) < CAPACITY and said and name.startswith(said[:min(len(said), len(name))]),
          f"a {length} byte path gives a problem cut to fit, nothing written past it")
    if code != 0:
        print("    ", errors[-600:])
code, said, errors = problem("/%s%n%x.conf", "(button :run")
check(code == 0 and said.startswith("/%s%n%x.conf:1: "), "a path holding printf's % is said as it is")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
