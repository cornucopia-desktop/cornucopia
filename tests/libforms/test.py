#!/usr/bin/env python3
"""libforms' problem line, "PATH:LINE: what", against hostile paths: one too long for it is cut,
never written past, and a short one keeps its whole line. Its number reads against hostile values:
only all of one finite number is read, a whole one past its range is refused, or the nearer end
when clamped, never cut down. Built with ASan and UBSan, so a write past the problem's end or an
overflow fails here. Usage: test.py. Needs clang."""
import os, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from headless import check
import headless

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
source = f"{repository}/figlibs/libforms/src"
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["clang", "-std=c23", "-D_GNU_SOURCE", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                "-I", source, f"{source}/forms.c", os.path.join(os.path.dirname(os.path.abspath(__file__)), "helper.c"),
                "-o", helper], check=True)
CAPACITY = 512


def problem(name, text):
    result = subprocess.run([helper, "problem", name, text], capture_output=True, text=True, timeout=30)
    return result.returncode, result.stdout.rstrip("\n"), result.stderr


code, said, errors = problem("/short.conf", "(button :run")
check(code == 0 and said.startswith("/short.conf:1: ") and len(said) > len("/short.conf:1: "),
      "a short path keeps its whole problem line, the path, the line and what")
for length in (CAPACITY - 20, CAPACITY - 4, CAPACITY - 1, CAPACITY, CAPACITY + 1, 4 * CAPACITY, 64 * CAPACITY):
    name = "/" + "p" * (length - 1)
    code, said, errors = problem(name, "(button :run")
    check(code == 0 and "ERROR" not in errors and len(said.encode()) < CAPACITY and said and name.startswith(said[:min(len(said), len(name))]),
          f"a {length} byte path gives a problem cut to fit, nothing written past it")
    if code != 0:
        print("    ", errors[-600:])
code, said, errors = problem("/%s%n%x.conf", "(button :run")
check(code == 0 and said.startswith("/%s%n%x.conf:1: "), "a path holding printf's % is said as it is")



def numbers(low, high, value):
    """forms_decimal, forms_integer and forms_integer_clamped of (n :v value)."""
    result = subprocess.run([helper, "number", str(low), str(high), value], capture_output=True, text=True, timeout=30)
    if result.returncode != 0:
        print("    ", result.stderr[-600:])
    return result.stdout.split()


INT64_MAX, INT64_MIN = 2 ** 63 - 1, -2 ** 63
for value, wanted, requirement in (
        ("5", ["5", "5", "5"], "a whole number is read by all three"),
        ('"-7"', ["-7", "-7", "-7"], "a number in text is read as one in a symbol"),
        ("1.5", ["1.5", "refused", "refused"], "a fraction is a decimal, never a whole number"),
        ("101", ["101", "refused", "100"], "a whole number past high is refused, or high when clamped"),
        ("-101", ["-101", "refused", "-100"], "a whole number under low is refused, or low when clamped"),
        ("99999999999999999999", ["1e+20", "refused", "100"],
         "a whole number past int64 is refused, or high when clamped, never cut down"),
        ("-99999999999999999999", ["-1e+20", "refused", "-100"], "one under int64 is low when clamped"),
        ('""', ["refused"] * 3, "empty text is no number, never 0"),
        ('" 5"', ["refused"] * 3, "a number after a space is no number"),
        ("5x", ["refused"] * 3, "a number with more after it is no number"),
        ("1e400", ["refused"] * 3, "a decimal too big to hold is refused"),
        ("nan", ["refused"] * 3, "nan is no number"),
        ("inf", ["refused"] * 3, "inf is no number"),
        ("(5)", ["refused"] * 3, "a list is no number"),
        ("(from \"/missing.conf\" :v)", ["refused"] * 3, "a missing value is no number")):
    check(numbers(-100, 100, value) == wanted, f"{requirement}: {value}")
check(numbers(INT64_MIN, INT64_MAX, "99999999999999999999")[1:] == ["refused", str(INT64_MAX)],
      "with int64's whole range, a number past it is still refused, and its end when clamped")

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
