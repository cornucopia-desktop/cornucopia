#!/usr/bin/env python3
"""oranger's forms config (decision 17): the built-in file is written out, binds come from the
user's file, :reload takes a new one but keeps the running one when the new one is broken, and
the monitors plugged in are listed between the markers, only when the markers are there.
Usage: test.py oranger/build/oranger. Needs wtype."""
import os, sys, time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, ".."))
import headless
from headless import check

built_in = open(os.path.join(here, "..", "..", "oranger", "build", "oranger.conf")).read()
tag = "tag/HEADLESS-1/"


def outside_list(text):
    """The config without the lines between the detected-monitors markers."""
    lines = text.splitlines(keepends=True)
    begin = next(index for index, line in enumerate(lines) if line.startswith("; --! detected monitors"))
    end = next(index for index, line in enumerate(lines) if line.startswith("; --! end !--"))
    return "".join(lines[:begin + 1] + lines[end:]), "".join(lines[begin + 1:end])


def shows(number):
    return oranger.wait_for({tag + str(number): "state=focused"})


oranger = headless.Oranger(sys.argv[1], outputs=1)
try:
    oranger.read(1)
    written, listed = outside_list(open(oranger.config).read())
    check(written == outside_list(built_in)[0],
          "with no config, oranger writes its built-in oranger.conf to ~/.config/oranger/")
    check('; (monitor :match "HEADLESS-1")\n' in listed,
          "the monitors plugged in are listed between the markers, as forms to copy")
    oranger.type("-M", "logo", "3", "-m", "logo")
    check(shows(3), "the built-in binds work: mod+3, mod being super, shows tag 3")

    oranger.write_config('(keyboard :mod alt)\n(bind :keys "mod+x" (:tag 5))\n(bind :keys "mod+z" (:tag 8))\n'
                         '(bind :keys "ctrl+r" (:reload))\n')
    oranger.type("-M", "logo", "-M", "shift", "r", "-m", "shift", "-m", "logo")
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
    check(open(oranger.config).read() == "(bind :keys \"mod+4\" (:tag 4)\n",
          "a config without the markers is left as it is")
finally:
    oranger.stop()



def appears(path):
    for _ in range(30):
        if os.path.exists(path):
            return True
        time.sleep(0.1)
    return False


# cornucopia's actions come in by (from PATH :action), the user's file first, so its action of a name wins
oranger = headless.Oranger(sys.argv[1], outputs=1, config='(from "~/.config/cornucopia/actions.conf" :action)\n'
                                                         '(from "~/shipped.conf" :action)\n'
                                                         '(bind :keys "ctrl+r" (:reload))\n'
                                                         '(bind :keys "mod+a" (:action mark))\n'
                                                         '(bind :keys "mod+b" (:action other))\n')
try:
    oranger.read(1)
    os.makedirs(oranger.scratch + "/config/cornucopia")
    with open(oranger.scratch + "/config/cornucopia/actions.conf", "w") as file:
        file.write('(action :name mark :run "touch ~/mine")\n')
    with open(oranger.scratch + "/shipped.conf", "w") as file:
        file.write('(action :name mark :run "touch ~/shipped")\n(action :name other :run "touch ~/other")\n')
    oranger.type("-M", "ctrl", "r", "-m", "ctrl")
    oranger.read(1)
    oranger.type("-M", "logo", "a", "-m", "logo")
    oranger.type("-M", "logo", "b", "-m", "logo")
    check(appears(oranger.scratch + "/mine") and appears(oranger.scratch + "/other")
          and not os.path.exists(oranger.scratch + "/shipped"),
          "(:action NAME) runs that action's :run with sh, taken in by from; the user's file wins a name")
finally:
    oranger.stop()

# a change to the config, or to a file it takes from, is read with no :reload, and what oranger
# shows stays as it was
markers = "; --! detected monitors\n; --! end !--\n"
oranger = headless.Oranger(sys.argv[1], outputs=1, config=markers + '(from "~/.config/actions.conf" :action)\n'
                                                                    '(bind :keys "mod+a" (:action mark))\n'
                                                                    '(bind :keys "mod+3" (:tag 3))\n')
try:
    oranger.read(1)
    oranger.type("-M", "logo", "3", "-m", "logo")
    shows(3)
    with open(oranger.scratch + "/config/actions.conf", "w") as file:
        file.write('(action :name mark :run "touch ~/mine")\n')
    time.sleep(0.5)
    oranger.type("-M", "logo", "a", "-m", "logo")
    check(appears(oranger.scratch + "/mine"), "a file the config takes from is read again when it changes")
    check(shows(3), "a reload keeps the tag shown")
    oranger.write_config(markers + '(bind :keys "mod+b" (:tag 5))\n')
    time.sleep(0.5)
    oranger.type("-M", "logo", "b", "-m", "logo")
    check(shows(5), "the config is read again when it changes")
finally:
    oranger.stop()

# a number that is empty, too big for its key or not finite is refused and said, never cut down or read as 0
oranger = headless.Oranger(sys.argv[1], outputs=1, config='(bind :keys "mod+t" (:tab 4294967297))\n'
                                                         '(monitor :match "HEADLESS-1" :x "" :y "")\n'
                                                         '(monitor :match "HEADLESS-1" :mm 99999999999)\n'
                                                         '(opacity :value nan :apps ("foot"))\n')
try:
    oranger.read(1)
    said = open(oranger.log).read()
    for problem in ("(bind ...): :tab cannot take 4294967297", "(monitor ...): :x and :y go together",
                    "(monitor ...): :mm needs", "(opacity ...): :value needs"):
        check(problem in said, "a bad number is said: " + problem)
finally:
    oranger.stop()

sys.exit(1 if headless.failures else 0)
