#!/usr/bin/env python3
"""pearuser's file dialog over kipp (pearuser/ws.md decision 39): an ask is read whole from its facts,
filters in order with mime types as globs, and nothing a hostile ask holds is taken as asked; a bad
topic, no kippsrv, or a kippsrv that never syncs is refused without hanging. An answer is checked
against the ask before anything is sent, every line carries its own topic, and the will cancels. Two
dialogs at once never cross. Usage: test.py. Needs odin."""
import fnmatch, os, socket, subprocess, sys, tempfile, threading, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_dialog/helper", f"-collection:libs={repository}/libs",
                "-out:" + helper], check=True)

os.makedirs(scratch + "/share/mime")
with open(scratch + "/share/mime/globs2", "w") as globs2:
    globs2.write("# comment\n50:image/png:*.png\n50:image/jpeg:*.jpg\n50:image/jpeg:*.jpeg\n50:text/plain:*.txt\nbroken line\n50:image/gif:\n")
environment = dict(os.environ, XDG_DATA_DIRS=scratch + "/share")


class Broker:
    """A kippsrv that holds retained, answers each subscribe with what matches and a sync (unless
    silent), and keeps every line each connection sent."""

    def __init__(self, retained, silent=False, path=scratch + "/kippsrv.sock"):
        self.retained, self.silent, self.path = retained, silent, path
        self.connections = []
        if os.path.exists(path):
            os.remove(path)
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen()
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            lines = []
            self.connections.append(lines)
            threading.Thread(target=self.serve, args=(connection, lines), daemon=True).start()

    def serve(self, connection, lines):
        connection.sendall(b"version\t2\tbroker=test\n")
        received = b""
        while chunk := connection.recv(4096):
            received += chunk
            while b"\n" in received:
                line, received = received.split(b"\n", 1)
                line = line.decode()
                lines.append(line)
                verb, _, pattern = line.partition("\t")
                if verb == "subscribe" and not self.silent:
                    for retained_line in self.retained:
                        if fnmatch.fnmatchcase(retained_line.split("\t")[1], pattern):
                            connection.sendall(retained_line.encode() + b"\n")
                    connection.sendall(f"sync\t{pattern}\n".encode())
        connection.close()

    def stop(self):
        self.server.close()
        time.sleep(0.1)


def run(*arguments, timeout=10):
    return subprocess.run([helper, *arguments], capture_output=True, text=True, timeout=timeout,
                          env=environment).stdout.splitlines()


def read(retained, topic="filechooser/test/1"):
    broker = Broker(retained)
    try:
        return run("read", topic, broker.path)
    finally:
        broker.stop()


def answered(retained, *paths, topic="filechooser/test/1"):
    """The helper's lines, and what it published, without connect and subscribe chatter."""
    broker = Broker(retained)
    try:
        lines = run("answer", topic, broker.path, *paths)
        time.sleep(0.1)
        sent = [line for line in broker.connections[0] if line.startswith(("publish", "will"))]
        return lines, sent
    finally:
        broker.stop()


topic = "filechooser/test/1"
folder = scratch + "/folder"
os.makedirs(folder)
open(folder + "/a.png", "w").close()
open(folder + "/b.txt", "w").close()

full = read([
    f"retain\t{topic}/filter/1\tname=Text\tmimes=text/plain",
    f"retain\t{topic}/filter/0\tname=Images\tglobs=*.webp\tmimes=image/png image/jpeg",
    f"retain\t{topic}/filter/x\tname=Junk\tglobs=*",
    f"retain\t{topic}\tkind=save\tname=report.pdf\tfolder={folder}\ttitle=Save As\tparent=abc-123\tfilter=1",
    f"retain\tfilechooser/other/9\tkind=open",
])
check(full == ["kind save", "multiple false", "folder " + folder, "name report.pdf", "title Save As",
               "parent abc-123", "filter Images *.webp *.png *.jpg *.jpeg", "filter Text *.txt", "shown 1"],
      "an ask is read whole: filters in order, mime types as their globs, a filter topic that is no number left out")

hostile = read([f"retain\t{topic}\tkind=save\tname=../../etc/passwd\tfolder=relative/folder\tmultiple=1\tfilter=7",
                f"retain\t{topic}/filter/0\tglobs=*.png"])
check(hostile == ["kind save", "multiple false", "folder none", "name passwd", "title none", "parent none",
                  "filter files *.png", "shown 0"],
      "a save's name is only a name, a relative folder is none, a save is never multiple, a filter out of range shows the first")
check(read([f"retain\t{topic}\tkind=open\tfilter=4", f"retain\t{topic}/filter/1\tname=One\tglobs=*.1",
           f"retain\t{topic}/filter/4\tname=Four\tglobs=*.4"])[-3:] == ["filter One *.1", "filter Four *.4", "shown 1"],
      "filter= names a filter by its number, which may skip one the asker could not carry")
check(read([f"retain\t{topic}\tkind=open\tfolder=/nowhere/at/all\tmultiple=1"])[:3] == ["kind open", "multiple true", "folder none"],
      "a folder that is not there is none")
check(read([f"retain\t{topic}\tkind=delete-everything"])[0].startswith("problem "), "an unknown kind is refused")
check(read([f"retain\t{topic}\tname=x"])[0].startswith("problem "), "an ask with no kind is refused")
check(read([])[0].startswith("problem "), "a topic kippsrv holds nothing at is refused")
for bad in ("filechooser/test/*", "other/1", "filechooser/te\x01st", "filechooser/test?"):
    check(read([], topic=bad)[0].startswith("problem "), f"the topic {bad!r} is refused")
check(run("read", topic, scratch + "/no.sock") == ["problem kippsrv is not running"], "no kippsrv is said")
silent = Broker([], silent=True)
started = time.monotonic()
check(run("read", topic, silent.path)[0].startswith("problem ") and time.monotonic() - started < 5,
      "a kippsrv that never syncs is given up on")
silent.stop()

open_ask = [f"retain\t{topic}\tkind=open"]
lines, sent = answered(open_ask, folder + "/a.png")
check(lines == ["answered"] and sent == [f"will\tpublish\tfilechooser/cancel\ttopic={topic}",
                                         f"publish\tfilechooser/path\ttopic={topic}\tpath={folder}/a.png",
                                         f"publish\tfilechooser/answer\ttopic={topic}\tpaths=1"],
      "an answer is each path then the count, after the will that cancels")
for paths, requirement in [((folder + "/a.png", folder + "/b.txt"), "two paths when one was asked"),
                           (("a.png",), "a relative path"),
                           ((folder,), "a folder for an open"),
                           ((folder + "/missing.png",), "a file that is not there for an open"),
                           ((folder + "/a\nb",), "a path with a newline"),
                           (("/" + "x" * 1100,), "a path too long for a kipp line"),
                           ((), "no path")]:
    lines, sent = answered(open_ask, *paths)
    check(lines[0].startswith("problem ") and not any(line.startswith("publish") for line in sent),
          f"{requirement} is refused and nothing is sent")
lines, sent = answered([f"retain\t{topic}\tkind=open\tmultiple=1"], folder + "/a.png", folder + "/b.txt")
check(lines == ["answered"] and sent[-1] == f"publish\tfilechooser/answer\ttopic={topic}\tpaths=2",
      "a multiple open answers every path")
lines, _ = answered([f"retain\t{topic}\tkind=open-folder"], folder + "/a.png")
check(lines[0].startswith("problem "), "a file for a folder is refused")
check(answered([f"retain\t{topic}\tkind=open-folder"], folder)[0] == ["answered"], "a folder answers a folder")
save_ask = [f"retain\t{topic}\tkind=save"]
check(answered(save_ask, folder + "/new.pdf")[0] == ["answered"], "a save to a new file in a folder is answered")
check(answered(save_ask, folder + "/a.png")[0] == ["answered"], "a save over a file passes the check; replacing is asked in pearuser")
check(answered(save_ask, scratch + "/no/such/new.pdf")[0][0].startswith("problem "), "a save into a missing folder is refused")
check(answered(save_ask, folder)[0][0].startswith("problem "), "a save onto a folder is refused")

broker = Broker(open_ask)
check(run("cancel", topic, broker.path) == ["cancelled"] and time.sleep(0.1) is None
      and f"publish\tfilechooser/cancel\ttopic={topic}" in broker.connections[0], "a cancel is its own publish")
broker.stop()

first, second = "filechooser/test/41-1", "filechooser/test/41-2"
broker = Broker([f"retain\t{first}\tkind=open", f"retain\t{second}\tkind=open"])
answers = {}
threads = [threading.Thread(target=lambda chosen, path: answers.__setitem__(chosen, run("answer", chosen, broker.path, path)),
                            args=(chosen, path)) for chosen, path in ((first, folder + "/a.png"), (second, folder + "/b.txt"))]
for thread in threads:
    thread.start()
for thread in threads:
    thread.join()
time.sleep(0.1)
names = [lines[0] for lines in broker.connections]
crossed = False
for lines in broker.connections:
    topics = {field for line in lines if line.startswith("publish") for field in line.split("\t") if field.startswith("topic=")}
    crossed |= len(topics) != 1
check(answers == {first: ["answered"], second: ["answered"]} and len(set(names)) == 2 and not crossed,
      "two dialogs at once connect under their own names and each publishes only its own topic")
broker.stop()

sys.exit(1 if headless.failures else 0)
