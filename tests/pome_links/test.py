#!/usr/bin/env python3
"""pome's links: the scanner finds paths, places and URLs in drawn rows, at the cells drawn, and
alt+arrow lights the nearest one that way, never the one already lit. Usage: test.py. Needs odin."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
helper = tempfile.mkdtemp() + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pome_links/helper", "-out:" + helper], check=True)


def run(*arguments):
    return subprocess.run([helper, *arguments], capture_output=True, timeout=10, check=True).stdout.decode()


def scan(*rows, left=0):
    return [tuple(line.split(" ", 4)) for line in run("scan", str(left), *rows).splitlines()]


def leftmost(row, direction, *places):
    found = run("leftmost", str(row), "0", direction, *places).strip()
    return None if found == "none" else int(found)


def nearest(row, cell, direction, *places):
    found = run("nearest", str(row), str(cell), direction, *places).strip()
    return None if found == "none" else int(found)


check(scan("see /etc/hosts now") == [("0", "Path", "4", "10", "/etc/hosts")], "a word with a slash is a path")
check(scan("src/main.odin(23:5) Error") == [("0", "Path", "0", "13", "src/main.odin")], "a bracket ends a path")
check(scan("main.odin:23:5: Error") == [("0", "Place", "0", "14", "main.odin:23:5")], "name.ext:line:col is a place, its last colon dropped")
check(scan("at src/a.c:9") == [("0", "Place", "3", "9", "src/a.c:9")], "path:line is a place")
check(scan('pome/src/main.odin:12:import "core:fmt"') == [("0", "Place", "0", "21", "pome/src/main.odin:12")], "a grep -n row's place ends at its line")
check(scan("src/a.c:3:4:error: no") == [("0", "Place", "0", "11", "src/a.c:3:4")], "a compiler row's place ends at its column")
check(scan("see https://example.org:8080/a") == [("0", "Url", "4", "26", "https://example.org:8080/a")], "a URL's port is not a line")
check(scan("go to https://example.org/a?b=1.") == [("0", "Url", "6", "25", "https://example.org/a?b=1")], "a URL, its trailing period dropped")
check(scan("ratio 3:4 and plain words.") == [], "words with no slash, dot or scheme are not links")
check(scan("x", "  ~/notes/today.md") == [("1", "Path", "2", "16", "~/notes/today.md")], "each row is scanned at its own row")
check(scan("abc /usr/lib", left=6) == [("0", "Path", "0", "6", "/usr/lib")], "a link scrolled partly off the left starts at the first drawn cell")
check(scan("abc /usr/lib", left=20) == [], "a link scrolled wholly off is not drawn")

row = ["0:0:4", "0:10:4", "0:30:4"]
check(nearest(0, 0, "Right", *row) == 1, "right lights the next link on the row")
check(nearest(0, 30, "Right", *row) is None, "no link that way lights nothing")
check(nearest(0, 11, "Left", *row) == 0, "the lit link is never lit again")
grid = ["0:20:4", "2:0:4", "3:22:4"]
check(nearest(0, 21, "Down", *grid) == 2, "down prefers the link below over one further aside")
check(nearest(0, 0, "Down", "rows=0-2", "0:5:3", "5:0:3", "1:9:3") == 2, "only the links in the rows given are lit")
check(nearest(3, 0, "Up", *grid) == 1, "up lights the link above nearest across")
check(nearest(2, 2, "Right", "2:40:4", "3:10:4") == 1, "a row aside costs less than many cells ahead")
check(leftmost(0, "Down", "0:20:4", "2:30:4", "2:5:4", "3:0:4") == 2, "the first down lights the leftmost link on the nearest row below")
check(leftmost(3, "Up", "0:0:4", "2:30:4", "2:5:4") == 2, "the first up lights the leftmost link on the nearest row above")
check(leftmost(0, "Down", "rows=0-2", "5:0:3", "1:9:3") == 1, "the first down keeps to the rows given")

sys.exit(1 if headless.failures else 0)
