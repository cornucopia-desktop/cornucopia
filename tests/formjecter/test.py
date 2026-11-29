#!/usr/bin/env python3
"""formjecter: with no config it writes the built-in one to the config home; an inject form puts
a value from fig's global.conf, times :times or as it is, into each matching line of another
program's config and leaves the rest of it; a file with no such line, or a product that is no finite
number, is left as it is, and that is said.
Usage: test.py formjecter/build/formjecter."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from headless import check
import headless


def run(binary, home):
    environment = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + "/config")
    return subprocess.run([binary], env=environment, capture_output=True, text=True, timeout=5)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)


home = tempfile.mkdtemp()
config = home + "/config"
run(sys.argv[1], home)
check(os.path.exists(config + "/formjecter/formjecter.conf"),
      "with no config, formjecter writes its built-in formjecter.conf to the config home")

write(config + "/fig/global.conf", '(look :cells 20 :theme "/x/nord.yaml")\n')
write(config + "/formjecter/formjecter.conf",
      '(inject :file "~/.config/foot/foot.ini" :line "font=Iosevka:pixelsize=$"\n'
      '  :value (from "~/.config/fig/global.conf" :cells) :times 0.8)\n'
      '(inject :file "~/.config/foot/foot.ini" :line "include=$"\n'
      '  :value (from "~/.config/fig/global.conf" :theme))\n'
      '(inject :file "~/.config/other.ini" :line "size=$" :value 3)\n')
write(config + "/foot/foot.ini", "[main]\ninclude=old.ini\nfont=Iosevka:pixelsize=12\npad=8x8\n")
write(config + "/other.ini", "colour=red\n")
result = run(sys.argv[1], home)
foot = open(config + "/foot/foot.ini").read()
check("font=Iosevka:pixelsize=16\npad=8x8\n" in foot,
      "the matching line takes global.conf's value times :times; the other lines stay")
check(foot.startswith("[main]\ninclude=/x/nord.yaml\n"), "without :times, a text value goes in as it is")
check(open(config + "/other.ini").read() == "colour=red\n" and "no line like size=$" in result.stdout,
      "a file with no matching line is left as it is, and formjecter says so")

write(config + "/formjecter/formjecter.conf",
      '(inject :file "~/.config/size.ini" :line "a=$" :value inf :times 2)\n'
      '(inject :file "~/.config/size.ini" :line "b=$" :value 1e300 :times 1e300)\n'
      '(inject :file "~/.config/size.ini" :line "c=$" :value " 5" :times 2)\n')
write(config + "/size.ini", "a=1\nb=1\nc=1\n")
result = run(sys.argv[1], home)
check(open(config + "/size.ini").read() == "a=1\nb=1\nc=1\n" and result.stdout.count(":times needs a number") == 3,
      "a :value or :times that is no finite number, or whose product is none, leaves the file as it is, said")

sys.exit(1 if headless.failures else 0)
