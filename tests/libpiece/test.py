#!/usr/bin/env python3
"""libpiece, a standalone piece's command line: --install puts the running binary in ~/.local/bin and
the files it owns where they go, replacing a link there rather than writing through it; --uninstall
takes away what is there, folders whole, and never follows a link out of them; --version, --license
and --readme print only when alone. Usage: test.py. Needs clang."""
import os, shutil, stat, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
subprocess.run([f"{repository}/libs/libpiece/build.sh"], check=True)
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run([f"{repository}/vendor/forms/libforms/build.sh"], check=True)
subprocess.run(["clang", "-std=c23", "-Wall", "-Wextra", f"-I{repository}/libs/libpiece/src",
                f"{repository}/tests/libpiece/helper/main.c", f"{repository}/libs/libpiece/build/libpiece.a",
                f"{repository}/vendor/forms/libforms/build/libforms.a", "-o", helper],
               check=True)
home = scratch + "/home"
binaries = home + "/.local/bin"
outside = scratch + "/outside"
os.makedirs(home)
os.makedirs(outside)


def run(*words, program=helper, path="/usr/bin:/bin", unset_home=False, xdg={}):
    environment = {key: value for key, value in os.environ.items() if not key.startswith("XDG_")}
    environment.update(xdg, HOME=home, PATH=path)
    if unset_home:
        del environment["HOME"]
    done = subprocess.run([program, *words], env=environment, capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def same_bytes(first, second):
    with open(first, "rb") as one, open(second, "rb") as other:
        return one.read() == other.read()


# ---- install
installed = binaries + "/probe"
code, said = run("binary", "probe")
check(code == 0 and same_bytes(installed, helper), "the running binary is copied into ~/.local/bin")
check(stat.S_IMODE(os.stat(installed).st_mode) == 0o755, "the installed binary is executable")
check(f"{binaries} is not on your PATH" in said, "a ~/.local/bin off PATH is said")
check("not on your PATH" not in run("binary", "probe", path=binaries + ":/usr/bin")[1], "one on PATH is not")
check(run("binary", "probe", program=installed)[0] == 0 and same_bytes(installed, helper),
      "the installed copy installing itself keeps its file")
check(not [name for name in os.listdir(binaries) if name.startswith(".")], "no staged file is left behind")

kept = outside + "/kept"
with open(kept, "w") as file:
    file.write("kept")
os.remove(installed)
os.symlink(kept, installed)
check(run("binary", "probe")[0] == 0 and not os.path.islink(installed) and open(kept).read() == "kept",
      "a link where the binary goes is replaced, not written through")

code, said = run("binary", "other", unset_home=True)
check(code == 1 and "no $HOME" in said and not os.path.exists(binaries + "/other"), "with no $HOME nothing is installed")

entry = home + "/.local/share/applications/probe.desktop"
check(run("file", "probe", "~/.local/share/applications/probe.desktop", "[Desktop Entry]\n")[0] == 0 and
      open(entry).read() == "[Desktop Entry]\n", "a file it owns is written, its folders made")
check(stat.S_IMODE(os.stat(entry).st_mode) == 0o644, "an owned file is 0644")
os.remove(entry)
os.symlink(kept, entry)
check(run("file", "probe", "~/.local/share/applications/probe.desktop", "new\n")[0] == 0 and
      not os.path.islink(entry) and open(kept).read() == "kept", "a link where an owned file goes is replaced, not written through")

# ---- uninstall
config = home + "/.config/probe"
os.makedirs(config + "/deeper")
open(config + "/deeper/file", "w").close()
os.symlink(outside, config + "/link out")
state = home + "/.local/state/probe"
os.makedirs(os.path.dirname(state))
os.symlink(outside, state)
code, said = run("uninstall", "probe", "~/.local/bin/probe", "~/.config/probe", "~/.local/state/probe", "~/.never/there")
check(code == 0 and not os.path.lexists(installed) and not os.path.lexists(config) and not os.path.lexists(state),
      "each owned path that is there is removed, folders whole")
check(os.path.exists(kept) and open(kept).read() == "kept", "a link inside an owned folder, or owned itself, is not followed")
check("uninstalled." in said, "an uninstall says it is done")
check(run("uninstall", "probe", "~/.config/probe")[1].strip() == "nothing of probe is here to remove.",
      "with nothing there it says so")

elsewhere = scratch + "/elsewhere"
check(run("file", "probe", "~/.config/probe/probe.conf", "x\n", xdg={"XDG_CONFIG_HOME": elsewhere})[0] == 0 and
      run("uninstall", "probe", "~/.config/probe", xdg={"XDG_CONFIG_HOME": elsewhere})[0] == 0 and
      not os.path.lexists(elsewhere + "/probe"), "with XDG_CONFIG_HOME set, uninstall takes what install put there")

locked = home + "/locked"
os.makedirs(locked + "/inside")
os.chmod(locked, 0o500)
if os.access(locked, os.W_OK):
    print("skip a path it cannot remove fails: running as root")
else:
    code, said = run("uninstall", "probe", "~/locked/inside")
    check(code == 1 and "uninstall left files" in said, "a path it cannot remove fails the uninstall")
os.chmod(locked, 0o700)

# ---- information
check(run("information", "probe", "--version") == (0, "probe 07\n"), "--version prints the name and its two digits")
check(run("information", "probe", "--license") == (0, "NOTICES\n"), "--license prints the notices")
check(run("information", "probe", "--readme") == (0, "README\n"), "--readme prints the readme")
check(run("information", "probe", "--version", "more")[0] == 3 and run("information", "probe", "-s")[0] == 3,
      "other arguments are left to the piece")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
