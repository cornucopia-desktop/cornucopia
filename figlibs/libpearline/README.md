# pearline

A command line that is bash, plus ops: Lua functions that reach the host program's state, run
in the host's own process. Shorthands put a Lua function's value into a line: `cp %s ~/backup/`.

Spec, 2026-11-28. libpearline implements it, for any fig program with a command line or
binds. The first host is pearuser. It grew out of oket's command line, without its `:` prefix. The
name: pear, and a command line.

libpearline is C with an Odin binding (`src/pearline.odin`), as libforms is, so a C program can
host it too (user, 2026-11-28). It builds against the host's Lua 5.4 headers; `build.sh` takes
Odin's.

```
cp %s ~/backup/
pick | open_tab
git branch --format='%(refname:short)' | pick_line | xargs git switch
make && close_tab
tar czf out.tgz %s && say done
```

## Terms

| term | meaning |
|---|---|
| host | the program that runs lines and owns the Lua state |
| ops table | the Lua table `pearline`, in every host |
| host table | the host's Lua table of primitives into its state, `pearuser` in pearuser |
| line | one command line, from a bind, a button or typed |
| step | a part of a line between operators |
| op | a function in the ops table, run as a step |
| op step | a step whose first word names an op |
| shell step | any other step |
| piece | shell steps next to each other, run as one `bash -c` |
| shorthand | a word `%name`, replaced by a Lua function's value |

## 1. Splitting a line into steps

A line is split at `|`, `&&`, `||` and `;`, only where bash would see them as operators:

- not inside `'...'`, `"..."` or `$'...'`
- not after a backslash
- not inside `` `...` ``, `$(...)`, `${...}` or a `( )` subshell

`|&` and `&` are not split. They stay inside a shell step, for bash.

A `#` at the start of a word, outside quotes, starts a comment. The rest of the line is
dropped.

A quote, `$(`, `${` or `(` that is never closed is an error, and the line does not run.

## 2. Op step or shell step

A step is an op step when its first word, outside quotes, is exactly the name of a function
in the ops table. Every other step is a shell step. So, to reach a program with an op's name:

- `command open_tab` or `/usr/bin/open_tab`
- `'open_tab'`, a quoted first word
- `X=1 open_tab`, a step that starts with an assignment

Op names are in snake_case. Programs seldom have `_` in their names, so clashes are rare.

An op step's shorthands are replaced first (section 5). Then its words are expanded as bash
expands them: variables, `~`, globs, `$(...)`, word splitting, and quotes taken off. The op
gets the words bash would give a program. A host may skip running bash for a step that has
nothing bash would expand, since the words come out the same.

These are errors in an op step, and the line does not run:

- `>` or `<` outside quotes: an op takes no redirections
- `&` or `|&` outside quotes: an op does not run in the background, and has no stderr to pipe

## 3. Pieces

Shell steps next to each other, with the operators between them as written, are one piece.
A piece runs as one `bash -c`. bash does all the shell work inside it: variables, globs,
`$(...)`, loops, redirections, `|&` and `&`.

A piece runs in its own bash, not in a terminal, and its output is captured, so it can be piped
(user, 2026-11-28). A host may show the output as well.

## 4. Operators, input and output

The steps run in order, one at a time.

| operator | the next step runs |
|---|---|
| `&&` | when the step before succeeded |
| `\|\|` | when the step before failed |
| `;` | always |
| `\|` | when the step before succeeded, with its output as input |

A pipe is buffered, not streamed. The step after `|` starts once the step before it has
ended, with all of its output.

- **An op succeeds** when it returns without a Lua error, and **fails** on a Lua error.
- **A piece succeeds or fails** by bash's exit status.
- **An op's output** is the string it returns, or the list of strings it returns, one a line.
  So one function can be an op and a shorthand's: `selection | trash` and `cp %s ~/x/`. An op
  may return nothing; piping an op that returned nothing into the next step is an error.
- **An op reads its input** with `line_input()`, which gives the piped text. It is an error
  when nothing was piped in. `line_piped()` says whether something was. An op that never
  reads its input ignores it, as a program does.

## 5. Shorthands

```lua
defshorthand("s", pearline.selection)
defshorthand("w", pearline.workspace)
```

- **`defshorthand(name, function)`** binds `%name` to a function. The name is letters, digits
  and `_`. Defining a name again replaces it.
- **Only a whole word outside quotes is a shorthand.** `%s` is one. `'%s'`, `"%s"`, `+%Y`
  and `${name%.txt}` are not, so printf formats, dates and bash's own `%` stay untouched. To
  pass the text `%s`, quote it.
- **A `%name` that no shorthand has is an error**, and the line does not run. It is never
  left in the line as text.
- **The function is called with no arguments when its step starts**, not when the line is
  read. So `open_tab x && echo %t` sees the new tab. A piece's shorthands are all called when
  the piece starts.
- **The function gives back a string or a list of strings.** A string becomes one word, and
  a list one word for each item. Each word is quoted for bash, so a path with spaces stays
  one word. Anything else is an error, and the step fails.
- **A shorthand's function may wait** (section 7), so `open_tab %p` can pick a file. Inside
  `$(...)` bash runs the text, and ops are not seen there; a shorthand is the way to put a Lua
  value inside a shell step.

## 6. Ops

```lua
-- Open PATH in a new tab.
function pearline.open_tab(path)
    pearuser.tabs.open(pearuser.paths.resolve(path))
end

-- One of the input's lines, picked in the picker.
function pearline.pick_line()
    local lines = {}
    for line in line_input():gmatch("[^\n]+") do lines[#lines + 1] = line end
    return pearuser.pick.line(lines)
end

-- The listing's selected paths, or the cursor's entry when none are.
function pearline.selection()
    local shown = pearuser.tabs.shown()
    local paths = pearuser.listing.selection(shown)
    if #paths == 0 then return { pearuser.listing.cursor(shown) } end
    return paths
end
```

- **An op is called with its words**, each a string. `3` arrives as the text `3`; the op
  reads the number itself.
- **The `--` lines directly above a function are its description.** The host finds them with
  `debug.getinfo(function, "S")`. A shorthand's description is its function's.
- A function can be an op, a shorthand's function, or both.

## 7. Waiting

A line runs as a Lua coroutine. A host primitive that waits (a picker, a file copy) yields,
and so does a piece, or an op step's expansion, while bash runs. The host resumes the line when the work ends. Between
yields, Lua runs on the host's frame, under the host's time limit, which counts per resume.

Cancelling a wait (closing a picker) ends the whole line. Nothing after it runs, `||`
included. So a picker always gives a value.

## 8. Problems

- **Before anything runs:** an unclosed quote, an unknown shorthand, or a redirection or `&`
  in an op step. The line does not run, and the host says why.
- **While running:** a Lua error fails its step, and the host says it. `||` can handle it, as
  in bash.

## 9. Loading, replacing and the overlay

The host's shipped Lua is built into the binary, runs first, and is never written out or
changed. Then the user's one file runs, from a path the host names (user, 2026-11-28). A
function or shorthand the file defines again replaces the shipped one, and the host says which.

- **A `--IGNORE` line right after a function** in the user's file skips it: the shipped one
  stays. The user's text is kept, to use again.
- **A `--DISABLED` line right after a shipped function** leaves it out: it does not run and is
  not offered. The user's file enables it by having its own, as toggling it in the overlay or
  editing it there does, and saving keeps that copy though it is as shipped; an op kept out of
  the way of a shorter name to type goes so (user, 2026-11-29).
- **The overlay** is the shipped Lua with each of the user's functions in place of the shipped
  one of its name, then the user's own. A unit is a function assigned to `pearline.NAME`, with
  the `--` lines right above it. Lua's own parser finds them (`debug.getinfo`); no grammar is
  needed.
- **Saving an edited overlay writes only the user's file.** A unit that differs from the
  shipped one of its name goes there, so an edited shipped op becomes the user's. One of the
  user's that the overlay has no more is taken out, and the shipped one is back. A shipped
  unit taken out of the overlay stays shipped.
- **Toggling** a unit writes or takes out its `--IGNORE` line, between the user's and the
  shipped one.
- **A user's file that cannot be cut into units** (unreadable, a syntax error, or an error when
  run) has no overlay; the library says why, and the host opens the file as plain text.
- The overlay runs its text to find the units, with its own globals; a shipped op meant to be
  copied reaches what it shares through globals, not the shipped file's locals.

## 10. Completion

- The first word of a step completes op names, and the programs on PATH (user, 2026-11-29): a
  program named as an op is left out, since the op runs. Ops come first unless the host's config
  says otherwise (pearuser: `(complete :ops-first true)`).
- A word starting with `%` completes shorthands.
- Each candidate shows its description.

## 11. What a host provides

- A Lua 5.4 state, and the name of its host table.
- How a piece runs, how an op step's words are expanded (both in bash), and where a line's last
  output goes.
- A status line for problems and replacements.
- The coroutine scheduler: start a line, and resume it when the work it waits on ends.
- The time limit per resume.
- Where the user's Lua file is.

The library itself provides the splitter, the step runner, `defshorthand`, `line_input` and
`line_piped`.
