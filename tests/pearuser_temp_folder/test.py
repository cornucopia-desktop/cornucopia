#!/usr/bin/env python3
"""pearuser's temp folder: a run's own stays while it runs, the next start removes what a killed
run left, and nothing outside it goes with it. Usage: test.py. Needs odin."""
import os, signal, stat, subprocess, sys, tempfile, shutil

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_temp_folder/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)
runtime_folder = scratch + "/run"
os.mkdir(runtime_folder, 0o700)
root = runtime_folder + "/pearuser"
environment = dict(os.environ, XDG_RUNTIME_DIR=runtime_folder)


def launch():
    return subprocess.Popen([helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=environment)


def started(process):
    """The run holding its folder, and the folder, or None and the problem."""
    word, _, rest = process.stdout.readline().strip().partition(" ")
    if word != "ok":
        process.wait()
        return None, rest
    return process, rest


def start():
    return started(launch())


def quit(process):
    process.stdin.close()
    process.wait()


first, first_folder = start()
check(first is not None and os.path.dirname(first_folder) == root, "a run's folder is under XDG_RUNTIME_DIR/pearuser")
check(stat.S_IMODE(os.stat(root).st_mode) == 0o700, "the root is the user's alone")

second, second_folder = start()
check(os.path.isdir(first_folder) and second_folder != first_folder, "a start keeps a running run's folder")
quit(second)
check(not os.path.exists(second_folder), "a run that quits removes its own folder")

outside = scratch + "/outside"
os.makedirs(outside + "/inner")
with open(outside + "/kept", "w") as file:
    file.write("kept")
os.symlink(outside, first_folder + "/to-outside")
os.symlink(outside + "/kept", first_folder + "/to-kept")
os.makedirs(first_folder + "/extracted/deeper")
first.send_signal(signal.SIGKILL)
first.wait()
check(os.path.isdir(first_folder), "a killed run leaves its folder")

third, third_folder = start()
check(not os.path.exists(first_folder), "the next start removes a killed run's folder")
check(os.path.isfile(outside + "/kept") and os.path.isdir(outside + "/inner"), "links out of it are removed, not followed")
quit(third)

runs = [started(process) for process in [launch() for _ in range(24)]]
folders = [folder for _, folder in runs]
check(all(process is not None for process, _ in runs) and len(set(folders)) == len(folders), "starts at once each get a folder of their own")
check(all(os.path.isdir(folder) for folder in folders), "no start's sweep takes a running run's folder")
for process, _ in runs:
    quit(process)

os.chmod(root, 0o770)
process, problem = start()
check(process is None, "a root others can open is refused")
os.chmod(root, 0o700)

shutil.rmtree(root)
os.symlink(outside, root)
process, problem = start()
check(process is None and not any(name.startswith("pearuser") for name in os.listdir(outside)), "a root that is a link is refused")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
