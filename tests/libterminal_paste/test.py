#!/usr/bin/env python3
"""libterminal's paste: without bracketed paste on, a line end or the end mark is refused and nothing
sent, and a forced paste sends line ends as return; with it on, every paste goes between the marks,
its control bytes as spaces, so a planted end mark cannot leave them. Usage: test.py. Needs odin, and
../build.sh run once for the libs."""
import os, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = os.path.realpath(tempfile.mkdtemp())
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/libterminal_paste/helper", f"-collection:libs={repository}/libs", "-out:" + helper], check=True)

shell = scratch + "/shell"
with open(shell, "w") as script:
    script.write('#!/bin/sh\n[ -n "$BRACKETED" ] && printf \'\\033[?2004h\'\nstty raw -echo\nprintf ready\nexec cat > "$KEPT"\n')
os.chmod(shell, 0o755)

def pasted(bracketed):
    """What the helper says of each paste, and the bytes the shell was sent."""
    kept = f"{scratch}/kept-{bracketed}"
    environment = dict(os.environ, SHELL=shell, KEPT=kept, BRACKETED="1" if bracketed else "")
    said = subprocess.run([helper], capture_output=True, text=True, timeout=20, env=environment).stdout.split()
    with open(kept, "rb") as sent:
        return said, sent.read()

said, sent = pasted(False)
check(said == ["true", "false", "false", "true"], "unbracketed: a line end and the end mark are refused, the empty paste is not")
check(sent == b"echo hix\ry", "unbracketed: refused pastes send nothing, a forced one sends its line end as return")

said, sent = pasted(True)
check(said == ["true", "true", "true", "true"], "bracketed: every paste is sent")
check(sent == b"\x1b[200~echo hi\x1b[201~" b"\x1b[200~ls\n\x1b[201~" b"\x1b[200~a [201~b\x1b[201~" b"\x1b[200~\x1b[201~" b"\x1b[200~x\ny\x1b[201~",
      "bracketed: each paste between the marks, a planted end mark's escape as a space")

sys.exit(1 if headless.failures else 0)
