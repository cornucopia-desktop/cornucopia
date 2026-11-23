// The terminal: libghostty-vt in the area, swapped with the home.
package figer

// (hole ghostty-build :tags figer) no foreign import; zig should build libghostty-vt.a for ../download-deps.sh and this file should link it.
// (hole terminal-open :tags figer :needs ghostty-build) no terminal; a shell on a pty, fed through libghostty-vt and drawn in the area.
terminal_draw :: proc(figer: ^Figer) {
}

// (hole terminal-open) runs nothing; the command should go to the terminal's shell and the terminal should show.
run :: proc(figer: ^Figer, command: string) {
}
