"""Shared test helpers: check, and the fields helper build."""
import os, subprocess, tempfile


failures = 0


def fields_helper():
    """Builds libsc2fields and tests/sc2_fields/helper; returns the helper's path."""
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    helper = os.path.join(tempfile.mkdtemp(), "helper")
    subprocess.run([os.path.join(root, "libsc2fields", "build.sh")], check=True)
    subprocess.run(["odin", "build", os.path.join(root, "tests", "sc2_fields", "helper"), "-out:" + helper], check=True)
    return helper


def check(condition, requirement):
    global failures
    print(("ok   " if condition else "FAIL ") + requirement)
    failures += not condition
