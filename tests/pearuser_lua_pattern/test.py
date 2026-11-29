#!/usr/bin/env python3
"""#lua-match? and #match? patterns as pearuser's highlighter judges them: where it gives a regex, the regex
finds a match exactly where Lua's string.find does; the patterns helix's queries use are never
refused; broken and hostile patterns are refused, never crash; a # in either is a character. Usage: test.py. Needs odin, cargo
and lua5.4."""
import os, re, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless


def check(condition, requirement, detail=None):
    headless.check(condition, requirement)
    if not condition and detail:
        print("     ", detail)


repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
helper = scratch + "/helper"
subprocess.run(["cargo", "build", "-q", "--release", "--manifest-path", f"{repository}/pearuser/rust-util-deps/Cargo.toml"], check=True)
subprocess.run(["odin", "build", f"{repository}/tests/pearuser_lua_pattern/helper", f"-collection:figlibs={repository}/figlibs", "-out:" + helper], check=True)

# from helix's and nvim-treesitter's highlights.scm
used = ["^#", "[#!]", "#!", "^[A-Z][A-Z%d_]*$", "^%u", "^_*[A-Z][A-Z%d_]*$", "^[%l_][%w_]*$", "^#!/", "^%-%-", "%.%.%.",
        "^[%a_]", "[\"']", "^%s*$", "^[%u%d_]+$", "^@", "^%p", "%x+", "^[^%s]", "[%[%]]"]
odd = ["", "^", "$", "^$", "-", "^-", "a-b", "a*", "%)*", "(ab)*", "a$b", "^^", "[]]", "[^]]", "[a-]",
       "[%a-z]", "[%]]", "x+?", "a.b", "|", "{2}", "\\", "[\\]", "(", ")", "()", "%%", "%-+", "é+"]
hostile = ["%", "[abc", "[", "[^", "%b()", "%f[%w]", "(a)%1", "%c", "[%W]", "%z", "a\0b", "(" * 500,
           "[" + "a-" * 300 + "]", "a*" * 400, "%" * 1001]
texts = ["", "FOO_1", "Foo", "foo_bar", "--x", "...", "#!/bin", "a-b", "ab", "aab", "ab)", "(ab)*", "a$b",
         "^x", "]", "[", "a", "-", "z", "x)", "_", "\t", "%", "é", "{2}", "|", "\\", "@x", "a.b", "a\nb"]


def lua_finds(pairs):
    """Lua's verdict per pair: true, false, or error for a pattern Lua refuses."""
    script = """for line in io.lines() do
  local p, t = line:match("^(%x*) (%x*)$")
  local function un(h) return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end)) end
  local ok, found = pcall(string.find, un(t), un(p))
  print(not ok and "error" or (found ~= nil and "true" or "false"))
end"""
    lines = "".join(f"{p.encode().hex()} {t.encode().hex()}\n" for p, t in pairs)
    return subprocess.run(["lua5.4", "-e", script], input=lines, capture_output=True, text=True, check=True).stdout.split()


def ours(pairs, *mode):
    lines = "".join(f"{p.encode().hex()} {t.encode().hex()}\n" for p, t in pairs)
    result = subprocess.run([helper, *mode], input=lines, capture_output=True, text=True, timeout=60)
    check(result.returncode == 0, "the helper ran through every pattern", result.stderr[-400:])
    return result.stdout.split()


pairs = [(pattern, text) for pattern in used + odd + hostile for text in texts]
theirs, mine = lua_finds(pairs), ours(pairs)
check(len(mine) == len(pairs), "a verdict for every pattern and text")
wrong = [(p, t, m, l) for (p, t), m, l in zip(pairs, mine, theirs) if m != "refused" and m != l]
check(not wrong, "a regex given finds a match exactly where Lua does", sorted({repr(p) for p, _, _, _ in wrong}))
refused = sorted({p for (p, _), m in zip(pairs, mine) if m == "refused" and p in used})
check(not refused, "no pattern of helix's queries is refused", refused)
lua_breaks = sorted({p for (p, _), m, l in zip(pairs, mine, theirs) if l == "error" and m != "refused"})
check(not lua_breaks, "a pattern Lua refuses is refused too", lua_breaks)
unsupported = sorted({p for (p, _), m in zip(pairs, mine) if p in ("%b()", "%f[%w]", "(a)%1", "%c", "[%W]") and m != "refused"})
check(not unsupported, "%b, %f, back references, %c and a complement in a set are refused", unsupported)


regexes = ["^#", "#!", "[#]", "^#[a-z]+", "\\#x", "a#b", "(#)", "^[A-Z_][A-Z0-9_]*$"]
regex_texts = ["#", "#!", "#if", "a#b", "\\#x", "#x", "x", "", "FOO", "(#)"]
regex_pairs = [(pattern, text) for pattern in regexes for text in regex_texts]
found = [str(re.search(pattern, text) is not None).lower() for pattern, text in regex_pairs]
mine = ours(regex_pairs, "regex")
check(mine == found, "a #match? regex with # in it finds a match where any regex engine does",
      sorted({p for (p, _), m, f in zip(regex_pairs, mine, found) if m != f}))

shutil.rmtree(scratch)
sys.exit(1 if headless.failures else 0)
