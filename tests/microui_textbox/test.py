#!/usr/bin/env python3
"""microui's textbox takes typed text. Usage: test.py. Needs odin."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["odin", "build", f"{repository}/tests/microui_textbox/helper", "-out:" + helper], check=True)

typed = subprocess.run([helper, "fi", "nd"], capture_output=True, text=True, timeout=10)
check(typed.returncode == 0 and typed.stdout.split() == ["fi", "find"], "text typed over two frames is all there")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
