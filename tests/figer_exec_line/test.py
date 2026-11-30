#!/usr/bin/env python3
"""figer's Exec line words, which pick and start an sc2 app in figer's window (Exec=sc2 NAME ...),
against hostile lines from desktop files: quotes and the spec's escapes, runs of blanks, an
unended quote, and empty and huge lines. Usage: test.py. Needs odin."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

here = os.path.dirname(os.path.abspath(__file__))
helper = os.path.join(tempfile.mkdtemp(), "helper")
subprocess.run(["odin", "build", os.path.join(here, "helper"), "-out:" + helper], check=True)


def words(line):
    """The words, or None when refused."""
    said = subprocess.run([helper, line], capture_output=True, text=True, timeout=10).stdout
    if said == "refused\n":
        return None
    return [word[1:-1] for word in said.splitlines()]


for line, wanted, requirement in (
        ("sc2 pearuser", ["sc2", "pearuser"], "words split on a space"),
        ("  sc2 \t pearuser  ", ["sc2", "pearuser"], "runs of spaces and tabs, leading and trailing, split once"),
        ('sc2 "my app" x', ["sc2", "my app", "x"], "a quoted word keeps its spaces"),
        ('sc2 a"b c"d', ["sc2", "ab cd"], "a quote inside a word joins it"),
        ('sc2 ""', ["sc2", ""], "an empty quoted word is a word"),
        ('sc2 "a\\"b"', ["sc2", 'a"b'], 'inside quotes \\" is a quote'),
        ('sc2 "\\$HOME \\`x\\` \\\\"', ["sc2", "$HOME `x` \\"], "inside quotes \\ escapes $, ` and \\"),
        ('sc2 "a\\nb"', ["sc2", "a\\nb"], "inside quotes \\ before anything else stays"),
        ("sc2 a\\ b", ["sc2", "a\\", "b"], "outside quotes \\ is no escape, so a space still splits"),
        ("", [], "an empty line has no words"),
        ("   ", [], "a blank line has no words"),
        ('sc2 "unended', None, "an unended quote is refused"),
        ('sc2 "a\\"', None, "a quote escaped away leaves the word unended"),
        ("sc2 " + "x" * 100000, ["sc2", "x" * 100000], "a huge word comes whole")):
    check(words(line) == wanted, f"{requirement}: {line[:40]!r}")

sys.exit(1 if headless.failures else 0)
