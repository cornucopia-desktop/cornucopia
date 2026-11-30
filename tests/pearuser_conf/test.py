#!/usr/bin/env python3
"""pearuser's .conf cut (pearuser/ws.md decision 16): a broken cornucopia config still opens as forms with the
damage kept to one piece, a foreign .conf does not, and a save gives back every byte not edited.
Usage: test.py. Needs odin, and ../build.sh run once for libforms."""
import os, subprocess, sys, tempfile, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_conf/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)


def cut(text):
    """The helper's lines for a file holding text."""
    path = scratch + "/probe.conf"
    with open(path, "w") as file:
        file.write(text)
    output = subprocess.run([helper, path], capture_output=True, text=True, check=True).stdout
    return output.replace(scratch + "/", "").splitlines()


lines = cut('; cornucopia\n(bar :height 1)\n(tabs :rows 2\n(theme "a ( b")\n\n(font :size 12) ; tail\n')
check(lines[:2] == ["Form 2 ", "Broken 3 probe.conf:3: this ( is never closed"],
      "a missing ) breaks its own form, named at its file line")
check(lines[2:4] == ["Form 4 ", "Form 6 "], "the forms after a missing ) still read")
check(lines[-2:] == ["whole", "forms"], "a broken cornucopia config keeps every byte and opens as forms")

lines = cut('(list\n  "text that runs\n(on" here)\n')
check(lines == ["Form 1 ", "whole", "forms"], "a ( in column 0 inside text does not cut the form")

lines = cut('[main]\n# see (man 5 foo)\nkey = value\n(odd)\nother = 2\n')
check(lines[-1] == "foreign", "an ini file with one form-shaped line is foreign")
check(cut("user nginx;\nhttp {\n}\n")[-1] == "foreign", "a file with no form is foreign")

lines = cut("(a 1)\n) stray\n(b 2)\n")
check(lines[:3] == ["Form 1 ", "Broken 2 probe.conf:2: a form starts with (", "Form 3 "], "a stray ) is one broken piece")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
