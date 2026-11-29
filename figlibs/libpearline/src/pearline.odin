// Binding for pearline.h.
package pearline

import lua "vendor:lua/5.4"

foreign import library "../build/libpearline.a"

START :: 0
AND :: 1
OR :: 2
ALWAYS :: 3
PIPE :: 4

OP_STEP :: 0
PIECE :: 1

Word :: struct {
    start, length: u32,  // in its step's text
}

Step :: struct {
    kind:            i32,
    opener:          i32,      // the operator before it
    text:            cstring,  // a piece is its shell steps with the operators between them as written
    shorthand_count: u32,
    shorthands:      [^]Word,  // its %name words, % included
}

Line :: struct {
    runs:       bool,     // false when a problem stops it before anything runs
    problem:    cstring,  // why, when it does not run
    step_count: u32,
    steps:      [^]Step,
}

// Each is called on a line's coroutine. piece_run and words_expand yield, and the host resumes
// the coroutine with their results when bash ends.
Host :: struct {
    piece_run:    lua.CFunction,  // (text, input): runs text in its own bash, input on stdin; gives output, exit status
    words_expand: lua.CFunction,  // (text): gives a list of the words bash makes of text
    say:          lua.CFunction,  // (text): a problem, for the host's status line
    file_replace: lua.CFunction,  // (path, text): text over the file whole; gives true, else nil and the problem
}

@(default_calling_convention = "c", link_prefix = "pearline_")
foreign library {
    open :: proc(state: ^lua.State, host: ^Host) ---
    read :: proc(state: ^lua.State, text: cstring) -> ^Line ---
    close :: proc(line: ^Line) ---
    // Pushes a new coroutine for text onto state's stack, and gives it. Resume it with no
    // arguments; its first resume fails with the problem when the line does not run. It ends
    // with the last step's output, when that step ran and gave one.
    start :: proc(state: ^lua.State, text: cstring) -> ^lua.State ---
    // Pushes the table of shorthands: each %name's function, by name.
    shorthands_push :: proc(state: ^lua.State) ---
    // The host's shipped Lua and the user's one file, by unit: a function assigned to
    // pearline.NAME, with the -- lines right above it. The shipped Lua is never changed.
    // Runs the shipped Lua, text, named name in its problems. False with the problem pushed.
    ship :: proc(state: ^lua.State, text, name: cstring) -> bool ---
    // Loads the user's file at path over the shipped Lua, again each time it is called. A
    // user's function with a --IGNORE line right after it is skipped. Pushes a list of what to
    // tell the user: problems, and the shipped names the file replaces.
    user_load :: proc(state: ^lua.State, path: cstring) ---
    // True with the problem pushed when the user's file cannot be cut into units: it cannot be
    // read, does not parse, or fails when run.
    user_broken_push :: proc(state: ^lua.State) -> bool ---
    // Pushes the shipped Lua with each of the user's units in place of the shipped one of its
    // name, then the user's own. False with the problem pushed.
    overlay_push :: proc(state: ^lua.State) -> bool ---
    // Writes text, an edited overlay, into the user's file: a unit that differs from the
    // shipped one goes there; one of the user's that text has no more is taken out. False with
    // the problem pushed.
    overlay_save :: proc(state: ^lua.State, text: cstring) -> bool ---
    // The unit at line of text, an unedited overlay, goes between the user's and the shipped
    // one. False with the problem pushed.
    overlay_toggle :: proc(state: ^lua.State, text: cstring, line: i32) -> bool ---
}

steps :: proc(line: ^Line) -> []Step {
    return line.steps[:line.step_count]
}

shorthands :: proc(step: ^Step) -> []Word {
    return step.shorthands[:step.shorthand_count]
}
