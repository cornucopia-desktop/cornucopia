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
}

steps :: proc(line: ^Line) -> []Step {
    return line.steps[:line.step_count]
}

shorthands :: proc(step: ^Step) -> []Word {
    return step.shorthands[:step.shorthand_count]
}
