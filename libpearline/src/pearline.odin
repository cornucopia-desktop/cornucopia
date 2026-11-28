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

Step :: struct {
    kind:   i32,
    opener: i32,      // the operator before it
    text:   cstring,  // a piece is its shell steps with the operators between them as written
}

Line :: struct {
    runs:    bool,     // false when a problem stops it before anything runs
    problem: cstring,  // why, when it does not run
    length:  u32,
    steps:   [^]Step,
}

@(default_calling_convention = "c", link_prefix = "pearline_")
foreign library {
    open :: proc(state: ^lua.State) ---
    read :: proc(state: ^lua.State, text: cstring) -> ^Line ---
    close :: proc(line: ^Line) ---
}

steps :: proc(line: ^Line) -> []Step {
    return line.steps[:line.length]
}
