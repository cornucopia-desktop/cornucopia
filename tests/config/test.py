#!/usr/bin/env python3
"""oranger's forms config (decision 17): the built-in file is written out, binds come from the
user's file, and :reload takes a new one but keeps the running one when the new one is broken.
Usage: test.py oranger/build/oranger. Needs wtype."""
import os, sys

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

built_in = open(os.path.join(here, "..", "..", "oranger", "oranger.conf")).read()
tag = "tag/HEADLESS-1/"


def shows(number):
    return oranger.wait_for({tag + str(number): "state=focused"})


oranger = headless.Oranger(sys.argv[1], outputs=1)
try:
    oranger.read(1)
    check(os.path.exists(oranger.config) and open(oranger.config).read() == built_in,
          "with no config, oranger writes its built-in oranger.conf to ~/.config/oranger/")
    oranger.type("-M", "logo", "3", "-m", "logo")
    check(shows(3), "the built-in binds work: mod+3, mod being super, shows tag 3")

    oranger.write_config('(keyboard :mod alt)\n(bind :keys "mod+x" (:tag 5))\n(bind :keys "mod+z" (:tag 8))\n'
                         '(bind :keys "ctrl+r" (:reload))\n')
    oranger.type("-M", "logo", "-M", "shift", "c", "-m", "shift", "-m", "logo")
    oranger.type("-M", "alt", "x", "-m", "alt")
    check(shows(5), "after :reload the new file's binds work, with mod as the new :mod")
    oranger.type("-M", "alt", "2", "-m", "alt")
    check(not oranger.wait_for({tag + "2": "state=focused"}, timeout=1),
          "a bind the user's file leaves out is gone, not taken from the built-in file")

    oranger.write_config('(bind :keys "mod+y" (:tag 7)\n')
    oranger.type("-M", "ctrl", "r", "-m", "ctrl")
    oranger.type("-M", "alt", "z", "-m", "alt")
    check(shows(8), "a file that does not parse leaves the running config as it was")
finally:
    oranger.stop()

oranger = headless.Oranger(sys.argv[1], outputs=1, config="(bind :keys \"mod+4\" (:tag 4)\n")
try:
    oranger.read(1)
    oranger.type("-M", "logo", "6", "-m", "logo")
    check(shows(6), "at start, a file that does not parse gives the built-in binds")
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
